// Order 748t: wire tests for typed chat, docs/PROTOCOL.md section 42 (the
// `say` message, the install check, the mute check, the cadence, the filter
// as seen on the wire, the ladder, `chat.json`). Rule 12 of that section is
// the list of cases. Written from the section text, from sections 25, 31 item
// 2 and 32 items 7 to 11, against a real WireServer on real sockets, with a
// fake clock and a temporary directory. Nothing here reads the handler, the
// store or the filter.
//
// Seams assumed (the implementation is written in parallel, section 42 rule
// 10 and the order file):
//
//   C1  `package:ludo_server/ludo_server.dart` exports `ChatStore`
//       (`lib/src/chat_store.dart`).
//   C2  `ChatStore({required Clock clock, String? dir, String? salt})`, the
//       shape of `StrikeStore`: a synchronous constructor; `dir` and `salt`
//       null is the in-memory ladder; `dir` set loads `<dir>/chat.json`;
//       `dir` set with a missing, short (under 32) or whitespace-bearing
//       `salt` throws, and the thrown object's toString() names
//       LUDO_STRIKE_SALT. An unparsable `chat.json` is renamed
//       `chat.json.bad-<epoch ms>` and the store starts empty (section 32
//       item 11).
//   C3  `RoomRegistry(..., ChatStore? chatStore)`: a named argument.
//   C4  The keyed hash of an install in `chat.json` is lower-case hex of
//       HMAC-SHA256(key = utf8(salt), message = utf8('chat:' + install)).
//       Tests recompute it and look for it as a substring of the file text,
//       never at a JSON path, so the layout is not pinned.
//   C5  The error frame of `CHAT_BLOCKED` and `CHAT_MUTED` carries `state`
//       and `until` in its `d`, next to `code` and `message`; `RATE_LIMITED`
//       from `say` carries `retry_ms` in its `d`.
//   C6  The log is whatever the server prints; the capture is a zone print
//       override, as in c684_short_codes_strikes_test.dart.
//
// Determinism: every scenario has its own FakeClock and temp directory.
// Nothing is random but the room link id and the seat tokens, and no
// assertion depends on either. A failure names its scenario and the command
// that re-runs it. There are no sleeps: "nothing else arrived" uses a ping
// barrier; "the file is written" waits on a condition.
//
// The 30 messages per second blanket limit runs on the fake clock too, so
// the scenarios that send many messages from one connection move the clock
// between them.
//
// Where the section is open the reading taken is marked AMBIGUITY here and
// listed in the report.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/queue_injection.dart';

const String _file = 'test/c748_say_wire_test.dart';

String _repro(String name) =>
    'scenario: "$name". Deterministic: fake clock, no seed. Reproduce with: '
    'cd packages/ludo_server && dart test $_file -n "$name"';

const String _salt = 'c748-test-salt-0123456789-abcdefghijklmnop';

/// A clean line and a blocked line. The blocked one is test data.
const String _ok = 'good game everyone';
const String _bad = 'fuck you';

const Duration _s1 = Duration(seconds: 1);
const Duration _s60 = Duration(seconds: 60);
const Duration _min10 = Duration(minutes: 10);
const Duration _h1 = Duration(hours: 1);
const Duration _h24 = Duration(hours: 24);

String _hmacHex(String salt, String value) =>
    Hmac(sha256, utf8.encode(salt)).convert(utf8.encode(value)).toString();

Map<String, Object?> _d(Map<String, Object?> frame) =>
    (frame['d'] ?? <String, Object?>{}) as Map<String, Object?>;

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

  static Future<_C> connect(Uri uri, String ip) async {
    final WebSocket ws = await WebSocket.connect(uri.toString(),
        headers: <String, String>{'X-Forwarded-For': ip});
    return _C._(ws, ip);
  }

  String send(String type, Map<String, Object?> data, {String? id}) {
    final String messageId = id ?? 'c748-msg-${++_n}';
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

  /// Ping barrier: every frame queued for this socket before the pong.
  Future<List<Map<String, Object?>>> sync() async {
    send('ping', <String, Object?>{});
    final List<Map<String, Object?>> frames = <Map<String, Object?>>[];
    for (int i = 0; i < 80; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == 'pong') {
        return frames;
      }
      frames.add(f);
    }
    throw TestFailure('no pong within 80 frames; saw $frames');
  }

  Future<Map<String, Object?>> untilType(String type, {int max = 40}) async {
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

  /// The first frame answering [id], skipping pushes that carry no `re`.
  Future<Map<String, Object?>> answerTo(String id, {int max = 40}) async {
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
  _Seat(this.c, this.seat, this.token, this.code, this.linkId, this.install,
      this.name);

  _C c;
  final int seat;
  final String token;
  final String code;
  final String linkId;
  final String? install;
  final String name;
}

// ---------------------------------------------------------------------
// Rig: an in-process server on a fake clock
// ---------------------------------------------------------------------

class _Rig {
  _Rig(this.name, {this.persist = true});

  final String name;
  final bool persist;
  final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 5, 12));
  final Directory dir = Directory.systemTemp.createTempSync('c748_');
  final List<String> logs = <String>[];
  final List<_C> clients = <_C>[];
  final Set<String> installs = <String>{};
  final Set<String> sentTexts = <String>{};
  late RoomRegistry registry;
  late WireServer server;
  late Uri uri;
  int _ipN = 0;
  int _instN = 0;
  int _nameN = 0;

  File get chatFile => File('${dir.path}/chat.json');

  int get nowMs => clock.now.millisecondsSinceEpoch;

  String freshIp() {
    final int n = ++_ipN;
    return '10.${(n >> 16) & 255}.${(n >> 8) & 255}.${n & 255}';
  }

  String freshInstall(String tag) {
    final String s = 'inst-$tag-${++_instN}-0123456789';
    installs.add(s);
    return s;
  }

  Future<void> boot() async {
    registry = RoomRegistry(
      clock: clock,
      secure: Random.secure(),
      strikeStore: persist
          ? StrikeStore(clock: clock, dir: dir.path, salt: _salt)
          : null,
      chatStore: persist
          ? ChatStore(clock: clock, dir: dir.path, salt: _salt)
          : ChatStore(clock: clock),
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

  Future<void> closeClients() async {
    for (final _C c in clients) {
      try {
        await c.close();
      } catch (_) {
        // a socket the server already closed
      }
    }
    clients.clear();
  }

  /// A new server process over the same directory and the same clock.
  Future<void> restart() async {
    await closeClients();
    await server.close();
    await boot();
  }

  /// Moves the fake clock.
  void advance(Duration d) => clock.advance(d);

  /// Moves the fake clock by [d] with every socket closed first, then runs
  /// the sweeps that read it, so a room cannot outlive the jump and a store
  /// housekeeping pass has run. Callers then build a new room.
  Future<void> age(Duration d) async {
    await closeClients();
    clock.advance(d);
    server.runTurnExpiryOnce();
    registry.reap();
  }

  Future<_C> open([String? ip]) async {
    final _C c = await _C.connect(uri, ip ?? freshIp());
    clients.add(c);
    return c;
  }

  /// A host. [install] null means a host with no install on its create_room.
  Future<_Seat> create({
    String? install,
    int players = 2,
    String? name,
  }) async {
    final _C c = await open();
    final String nm = name ?? 'Host${++_nameN}';
    c.send('create_room', <String, Object?>{
      'name': nm,
      'players': players,
      if (install != null) 'install': install,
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
        install,
        nm);
  }

  /// A guest by typed code (install required) or, with [viaLink], by link
  /// (install optional).
  Future<_Seat> join(
    _Seat host, {
    String? install,
    bool viaLink = false,
    String? name,
  }) async {
    final _C c = await open();
    final String nm = name ?? 'Guest${++_nameN}';
    c.send('join_room', <String, Object?>{
      if (viaLink) 'link': host.linkId else 'code': host.code,
      'name': nm,
      if (install != null) 'install': install,
    });
    final Map<String, Object?> sa = await c.next();
    if (sa['t'] != 'seat_assigned') {
      throw TestFailure('join_room should seat at once; got ${sa['t']}: '
          '${sa['d']}');
    }
    final Map<String, Object?> room = await c.untilType('room');
    await c.sync();
    await host.c.sync();
    return _Seat(c, _d(sa)['seat']! as int, _d(sa)['seat_token']! as String,
        host.code, _d(room)['link_id']! as String, install, nm);
  }

  /// A two-seat LOBBY room. Both seats carry an install unless told not to.
  Future<(_Seat, _Seat)> pair({
    String? hostInstall,
    String? guestInstall,
    bool hostHasInstall = true,
    bool guestHasInstall = true,
  }) async {
    final String? hi =
        hostInstall ?? (hostHasInstall ? freshInstall('host') : null);
    final String? gi =
        guestInstall ?? (guestHasInstall ? freshInstall('guest') : null);
    final _Seat h = await create(install: hi);
    final _Seat g =
        gi == null ? await join(h, viaLink: true) : await join(h, install: gi);
    return (h, g);
  }

  /// Sends one `say` and returns the frame that answers it.
  Future<Map<String, Object?>> say(_Seat s, Object? text) async {
    if (text is String) {
      sentTexts.add(text);
    }
    final String id = s.c.send('say', <String, Object?>{'text': text});
    return s.c.answerTo(id);
  }

  Future<Map<String, Object?>> sayRaw(_Seat s, Map<String, Object?> d) async {
    final String id = s.c.send('say', d);
    return s.c.answerTo(id);
  }

  /// Moves the clock to the end of a mute whose frame carried [until].
  void advanceTo(int until) {
    final int ms = until - nowMs;
    if (ms > 0) {
      advance(Duration(milliseconds: ms));
    }
  }

  /// Sends [n] blocked lines from [s], moving the clock to the end of each
  /// mute but the last one. Returns the `d` of the last answer.
  Future<Map<String, Object?>> climb(_Seat s, int n) async {
    Map<String, Object?> last = <String, Object?>{};
    for (int i = 1; i <= n; i++) {
      final Map<String, Object?> f = await say(s, _bad);
      expectErr(f, 'CHAT_BLOCKED', because: 'setup: blocked line $i of $n');
      last = _d(f);
      if (i < n) {
        final Object? until = last['until'];
        if (until is int) {
          advanceTo(until);
        }
      }
    }
    return last;
  }

  /// A room for the same install, the first seat of it.
  Future<_Seat> freshSeat(String install) async {
    final _Seat h = await create(install: install);
    return h;
  }

  Future<void> resumeOn(_Seat s) async {
    final _C c = await open();
    c.send('resume', <String, Object?>{'code': s.code, 'seat_token': s.token});
    final Map<String, Object?> sa = await c.next();
    if (sa['t'] != 'seat_assigned') {
      throw TestFailure('resume should answer seat_assigned first; got '
          '${sa['t']}: ${sa['d']}');
    }
    await c.untilType('room');
    await c.sync();
    s.c = c;
  }

  /// chat.json as text, waiting (bounded, on the condition) for it to exist
  /// and satisfy [ready] when given.
  Future<String> fileText({bool Function(String)? ready}) async {
    String text = '';
    for (int i = 0; i < 300; i++) {
      text = chatFile.existsSync() ? chatFile.readAsStringSync() : '';
      if (text.isNotEmpty && (ready == null || ready(text))) {
        return text;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return text;
  }

  Future<void> dispose() async {
    await closeClients();
    await server.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {
      // best effort
    }
  }
}

void _scenario(
  String name,
  Future<void> Function(_Rig r) body, {
  bool persist = true,
  bool checkLogs = true,
  Timeout? timeout,
}) {
  test(name, () async {
    final _Rig r = _Rig(name, persist: persist);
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
      if (checkLogs) {
        _checkLogs(r);
      }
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

/// Section 42 rule 10: no typed text and no install in any log line, whole
/// or in part. Whole texts of 8 characters or more are checked in every
/// scenario; the dedicated log scenario checks parts too.
void _checkLogs(_Rig r) {
  final Set<String> secrets = <String>{
    ...r.installs,
    ...r.installs.map((String i) => _hmacHex(_salt, i)),
    ...r.installs.map((String i) => _hmacHex(_salt, 'chat:$i')),
    ...r.sentTexts.where((String t) => t.trim().length >= 8),
  };
  for (final String line in r.logs) {
    for (final String s in secrets) {
      if (line.contains(s)) {
        throw TestFailure('rule 10: a log line carries a secret string '
            '"${s.length > 12 ? s.substring(0, 12) : s}..." (an install, a '
            'keyed hash or a typed line); line: $line');
      }
    }
  }
}

// ---------------------------------------------------------------------
// Assertions
// ---------------------------------------------------------------------

void expectErr(
  Map<String, Object?> frame,
  String code, {
  required String because,
}) {
  if (frame['t'] != 'error') {
    throw TestFailure('$because: expected an error frame with code $code, '
        'got a "${frame['t']}" frame: ${frame['d']}');
  }
  final Object? got = _d(frame)['code'];
  if (got != code) {
    throw TestFailure('$because: expected error code $code, got $got '
        '(message: "${_d(frame)['message']}")');
  }
}

void expectSayPush(
  Map<String, Object?> frame, {
  required int seat,
  required String text,
  required String? re,
  required String because,
}) {
  expect(frame['t'], 'say',
      reason: '$because: expected a say push, got "${frame['t']}" '
          '${frame['d']}');
  if (re == null) {
    expect(frame.containsKey('re'), isFalse,
        reason: '$because: the other sockets\' copy has no re (rule 9); got '
            're=${frame['re']}');
  } else {
    expect(frame['re'], re,
        reason: '$because: the sender\'s copy carries re equal to the '
            'request id (rule 9)');
  }
  expect(frame.containsKey('seq'), isFalse,
      reason: '$because: rule 9, a say carries no seq; got ${frame['seq']}');
  expect(_d(frame).containsKey('seq'), isFalse,
      reason: '$because: rule 9, a say carries no seq in d; got ${frame['d']}');
  expect(_d(frame), <String, Object?>{'seat': seat, 'text': text},
      reason: '$because: rule 9, d is the sender seat and the collapsed '
          'text and nothing else');
}

/// One admitted `say`: the sender's copy with `re`, the others' without.
Future<void> admit(
  _Rig r,
  _Seat sender,
  List<_Seat> others,
  String text, {
  String? relayed,
  required String because,
}) async {
  r.sentTexts.add(text);
  final String id = sender.c.send('say', <String, Object?>{'text': text});
  final Map<String, Object?> mine = await sender.c.next();
  expectSayPush(mine,
      seat: sender.seat,
      text: relayed ?? text,
      re: id,
      because: '$because, sender seat ${sender.seat}');
  for (final _Seat o in others) {
    final Map<String, Object?> theirs = await o.c.next();
    expectSayPush(theirs,
        seat: sender.seat,
        text: relayed ?? text,
        re: null,
        because: '$because, other seat ${o.seat}');
  }
}

/// No `say` frame reached [s] since its last read.
Future<void> expectNoSay(_Seat s, {required String because}) async {
  final List<Map<String, Object?>> frames = await s.c.sync();
  expect(frames.where((Map<String, Object?> f) => f['t'] == 'say'), isEmpty,
      reason: '$because: seat ${s.seat} must not receive a say; got $frames');
}

Map<String, Object?> expectBlocked(
  Map<String, Object?> f, {
  required String state,
  required int? until,
  required String because,
}) {
  expectErr(f, 'CHAT_BLOCKED', because: because);
  final Map<String, Object?> d = _d(f);
  expect(d['state'], state,
      reason: '$because: CHAT_BLOCKED d.state expected "$state"; got $d');
  expect(d.containsKey('until'), isTrue,
      reason: '$because: CHAT_BLOCKED d must carry until (null when none); '
          'got $d');
  expect(d['until'], until,
      reason: '$because: CHAT_BLOCKED d.until expected $until; got $d');
  return d;
}

Map<String, Object?> expectMuted(
  Map<String, Object?> f, {
  required String state,
  required int? until,
  required String because,
}) {
  expectErr(f, 'CHAT_MUTED', because: because);
  final Map<String, Object?> d = _d(f);
  expect(d['state'], state,
      reason: '$because: CHAT_MUTED d.state expected "$state"; got $d');
  expect(d.containsKey('until'), isTrue,
      reason: '$because: CHAT_MUTED d must carry until (null when off); '
          'got $d');
  expect(d['until'], until,
      reason: '$because: CHAT_MUTED d.until expected $until; got $d');
  return d;
}

/// Starts the game of a two-seat room and drains the start frames.
Future<void> startGame(_Seat host, _Seat guest) async {
  host.c.send('start_game', <String, Object?>{});
  await host.c.untilType('game_started');
  await guest.c.untilType('game_started');
  await host.c.untilType('turn');
  await guest.c.untilType('turn');
  await host.c.sync();
  await guest.c.sync();
}

Future<void> finishGame(_Rig r, _Seat host, _Seat guest) async {
  final Room? room = r.registry.lookup(host.code);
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
    now: r.clock.now,
  );
  host.c.send('move', <String, Object?>{'token': 3, 'face': 3});
  await host.c.untilType('game_over');
  await guest.c.untilType('game_over');
  await host.c.sync();
  await guest.c.sync();
}

void main() {
  // -------------------------------------------------------------------
  group('rule 1: the payload', () {
    _scenario(
        'BAD_FIELD for every malformed payload, then a clean line '
        'still admitted (a refusal costs no cadence and keeps the socket)',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      final List<(String, Map<String, Object?>)> rows =
          <(String, Map<String, Object?>)>[
        ('empty string', <String, Object?>{'text': ''}),
        ('spaces only', <String, Object?>{'text': '     '}),
        ('newline only', <String, Object?>{'text': '\n'}),
        ('81 code points', <String, Object?>{'text': _long(81)}),
        ('200 code points', <String, Object?>{'text': _long(200)}),
        ('81 emoji', <String, Object?>{'text': '\u{1F600}' * 81}),
        ('a number', <String, Object?>{'text': 5}),
        ('zero', <String, Object?>{'text': 0}),
        ('null', <String, Object?>{'text': null}),
        ('true', <String, Object?>{'text': true}),
        (
          'a list',
          <String, Object?>{
            'text': <Object?>['hi']
          }
        ),
        (
          'an object',
          <String, Object?>{
            'text': <String, Object?>{'a': 'hi'}
          }
        ),
        ('missing key', <String, Object?>{}),
        ('an extra key', <String, Object?>{'text': 'hi', 'x': 1}),
        ('the wrong key', <String, Object?>{'message': 'hi'}),
        ('RLO U+202E', <String, Object?>{'text': 'ab\u202ecd'}),
        ('LRE U+202A', <String, Object?>{'text': 'ab\u202acd'}),
        ('RLE U+202B', <String, Object?>{'text': 'ab\u202bcd'}),
        ('PDF U+202C', <String, Object?>{'text': 'ab\u202ccd'}),
        ('LRO U+202D', <String, Object?>{'text': 'ab\u202dcd'}),
        ('LRI U+2066', <String, Object?>{'text': 'ab\u2066cd'}),
        ('RLI U+2067', <String, Object?>{'text': 'ab\u2067cd'}),
        ('FSI U+2068', <String, Object?>{'text': 'ab\u2068cd'}),
        ('PDI U+2069', <String, Object?>{'text': 'ab\u2069cd'}),
        ('ZWSP U+200B', <String, Object?>{'text': 'ab\u200bcd'}),
        ('ZWNJ U+200C', <String, Object?>{'text': 'ab\u200ccd'}),
        ('ZWJ U+200D', <String, Object?>{'text': 'ab\u200dcd'}),
        ('word joiner U+2060', <String, Object?>{'text': 'ab\u2060cd'}),
        ('BOM U+FEFF', <String, Object?>{'text': 'ab\ufeffcd'}),
        ('NUL U+0000', <String, Object?>{'text': 'ab\u0000cd'}),
        ('SOH U+0001', <String, Object?>{'text': 'ab\u0001cd'}),
        ('BEL U+0007', <String, Object?>{'text': 'ab\u0007cd'}),
        ('ESC U+001B', <String, Object?>{'text': 'ab\u001bcd'}),
        ('US U+001F', <String, Object?>{'text': 'ab\u001fcd'}),
        ('DEL U+007F', <String, Object?>{'text': 'ab\u007fcd'}),
        ('C1 U+0080', <String, Object?>{'text': 'ab\u0080cd'}),
        ('C1 U+0085', <String, Object?>{'text': 'ab\u0085cd'}),
        ('C1 U+009F', <String, Object?>{'text': 'ab\u009fcd'}),
        // AMBIGUITY: a newline in the middle. Rule 1 lists "newline" among
        // the BAD_FIELD cases (rule 12), and U+000A is in the control range,
        // so the reading taken is that only spaces collapse and an inner
        // line break is refused.
        ('newline inside', <String, Object?>{'text': 'ab\ncd'}),
        ('carriage return inside', <String, Object?>{'text': 'ab\rcd'}),
        ('tab inside', <String, Object?>{'text': 'ab\tcd'}),
        // Leading and trailing control characters are not whitespace the
        // trim removes when they are not whitespace: NUL, ZWSP, BOM.
        ('leading ZWSP', <String, Object?>{'text': '\u200bhello'}),
        ('trailing RLO', <String, Object?>{'text': 'hello\u202e'}),
      ];
      final List<String> failures = <String>[];
      for (final (String label, Map<String, Object?> d) in rows) {
        r.advance(_s1 + const Duration(milliseconds: 1));
        final Map<String, Object?> f = await r.sayRaw(h, d);
        if (f['t'] != 'error' || _d(f)['code'] != 'BAD_FIELD') {
          failures.add('$label: expected BAD_FIELD, got ${f['t']} '
              '${f['d']}');
        }
      }
      expect(failures, isEmpty,
          reason: 'rule 1: every one of these is BAD_FIELD:\n'
              '${failures.join('\n')}');
      // The socket is still open and no refusal used the cadence: a clean
      // line is admitted now with no clock move beyond the 1 s steps.
      await admit(r, h, <_Seat>[g], _ok,
          because: 'a clean line after ${rows.length} refused ones');
      await expectNoSay(h, because: 'nothing else to the sender');
    });

    _scenario('80 code points are admitted, 81 are not', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      final String eighty = _long(80);
      expect(eighty.runes.length, 80, reason: 'setup: table text length');
      await admit(r, h, <_Seat>[g], eighty, because: '80 code points');
      r.advance(_s60);
      final Map<String, Object?> f = await r.say(h, '${eighty}x');
      expectErr(f, 'BAD_FIELD', because: '81 code points');
      r.advance(_s1);
      await admit(r, g, <_Seat>[h], eighty, because: '80 code points, guest');
    });

    _scenario('an emoji counts as one code point: 80 emoji are admitted',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      final String eighty = '\u{1F600}' * 80;
      expect(eighty.runes.length, 80);
      expect(eighty.length, 160, reason: 'setup: 160 UTF-16 units');
      await admit(r, h, <_Seat>[g], eighty,
          because: '80 emoji are 80 code points, not 160');
    });

    _scenario('one emoji alone is admitted', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], '\u{1F44D}', because: 'one emoji');
    });

    _scenario('Arabic text is admitted and relayed as typed', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], 'يلا نلعب مرة ثانية',
          because: 'Arabic script');
    });

    _scenario('the text is trimmed and relayed trimmed', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], '   good game   ',
          relayed: 'good game', because: 'surrounding spaces');
    });

    _scenario('runs of inner spaces collapse to one space', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], 'well     played    all',
          relayed: 'well played all', because: 'inner spaces collapse');
    });

    _scenario('the limit is measured on the collapsed text', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      final String raw = 'a${' ' * 100}b';
      expect(raw.runes.length, greaterThan(80));
      await admit(r, h, <_Seat>[g], raw,
          relayed: 'a b', because: '102 raw code points, 3 collapsed');
      r.advance(_s60);
      final String padded = '${_long(80)}    ';
      await admit(r, h, <_Seat>[g], padded,
          relayed: _long(80),
          because: '80 code points plus trailing spaces trimmed');
    });

    _scenario('an empty line after the collapse is BAD_FIELD', (_Rig r) async {
      final (_Seat h, _) = await r.pair();
      final Map<String, Object?> f = await r.say(h, '   ');
      // AMBIGUITY: U+00A0 is whitespace to the trim of most runtimes. The
      // reading taken is that a no-break space is whitespace; if the
      // implementation keeps it as a visible character this case admits.
      expectErr(f, 'BAD_FIELD', because: 'only whitespace after trim');
    });

    _scenario('a payload error comes before the install check', (_Rig r) async {
      final _Seat h = await r.create();
      final Map<String, Object?> f = await r.say(h, '');
      expectErr(f, 'BAD_FIELD',
          because: 'rule 2: the payload step runs before the install check, '
              'so a seat with no install and an empty line gets BAD_FIELD');
    });

    _scenario('a payload error comes before the mute check', (_Rig r) async {
      final (_Seat h, _) = await r.pair();
      await r.climb(h, 2);
      final Map<String, Object?> f = await r.say(h, '');
      expectErr(f, 'BAD_FIELD',
          because: 'rule 2: a muted seat sending an empty line gets '
              'BAD_FIELD, the payload step first');
    });
  });

  // -------------------------------------------------------------------
  group('rule 2: who and when', () {
    _scenario('LOBBY admits a say', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, g, <_Seat>[h], _ok, because: 'LOBBY');
    });

    _scenario('PLAYING admits a say, also from the seat not on turn',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await startGame(h, g);
      // The host moves first (docs/RULES.md rule 4); the guest is not on
      // turn and may say.
      await admit(r, g, <_Seat>[h], _ok, because: 'PLAYING, not on turn');
      await admit(r, h, <_Seat>[g], _ok, because: 'PLAYING, on turn');
    });

    _scenario('FINISHED admits a say', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await startGame(h, g);
      await finishGame(r, h, g);
      await admit(r, g, <_Seat>[h], _ok, because: 'FINISHED');
    });

    _scenario('a socket with no seat gets BAD_SEAT_TOKEN', (_Rig r) async {
      await r.create();
      final _C stranger = await r.open();
      final String id =
          stranger.send('say', <String, Object?>{'text': 'hello there'});
      final Map<String, Object?> f = await stranger.answerTo(id);
      expectErr(f, 'BAD_SEAT_TOKEN',
          because: 'section 25 rule 2 ladder: no identity on the socket');
    });

    _scenario('the install check comes before the mute and the cadence',
        (_Rig r) async {
      // A seat with no install is never muted; the answer is the install
      // error whatever the clock says.
      final _Seat h = await r.create();
      final Map<String, Object?> f1 = await r.say(h, _ok);
      expectErr(f1, 'CHAT_UNAVAILABLE',
          because: 'rule 3: no install on the seat');
      r.advance(_s1);
      final Map<String, Object?> f2 = await r.say(h, _bad);
      expectErr(f2, 'CHAT_UNAVAILABLE',
          because: 'rule 3: no install, also for a line the filter would '
              'block: the filter is not run');
    });
  });

  // -------------------------------------------------------------------
  group('rule 3: the install', () {
    _scenario(
        'a host created with no install gets CHAT_UNAVAILABLE and the '
        'socket stays open', (_Rig r) async {
      final _Seat h = await r.create();
      final Map<String, Object?> f = await r.say(h, _ok);
      expectErr(f, 'CHAT_UNAVAILABLE', because: 'host with no install');
      expect(h.c.closed, isFalse, reason: 'the connection stays open');
      final List<Map<String, Object?>> after = await h.c.sync();
      expect(after, isEmpty, reason: 'nothing else is sent: $after');
      r.advance(_s1);
      final Map<String, Object?> f2 = await r.say(h, '');
      expectErr(f2, 'BAD_FIELD', because: 'still the same open connection');
    });

    _scenario(
        'a guest by link with no install gets CHAT_UNAVAILABLE, a host '
        'with an install still speaks', (_Rig r) async {
      final (_Seat h, _Seat g) =
          await r.pair(guestHasInstall: false, hostHasInstall: true);
      final Map<String, Object?> f = await r.say(g, _ok);
      expectErr(f, 'CHAT_UNAVAILABLE', because: 'guest with no install');
      await admit(r, h, <_Seat>[g], _ok,
          because: 'the host has an install and speaks to a seat that '
              'cannot');
    });

    _scenario('a link guest that carried an install can speak', (_Rig r) async {
      final _Seat h = await r.create(install: r.freshInstall('h'));
      final _Seat g =
          await r.join(h, viaLink: true, install: r.freshInstall('g'));
      await admit(r, g, <_Seat>[h], _ok, because: 'link join with install');
    });

    _scenario('the install of a seat survives a resume on a new socket',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await r.resumeOn(g);
      await admit(r, g, <_Seat>[h], _ok, because: 'after resume');
    });
  });

  // -------------------------------------------------------------------
  group('rule 5: the cadence', () {
    _scenario(
        '24999 ms is RATE_LIMITED with retry_ms 1, 25000 ms is admitted '
        '(section 49)', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], _ok, because: 'first line at t=0');
      r.advance(const Duration(milliseconds: 1000));
      final Map<String, Object?> early = await r.say(h, _ok);
      expectErr(early, 'RATE_LIMITED', because: 'a second line at +1000 ms');
      expect(_d(early)['retry_ms'], 24000,
          reason: 'rule 5: retry_ms is the ms until admit, measured from '
              'the last ADMITTED line; got ${_d(early)}');
      r.advance(const Duration(milliseconds: 23999));
      final Map<String, Object?> almost = await r.say(h, _ok);
      expectErr(almost, 'RATE_LIMITED', because: 'at +24999 ms');
      expect(_d(almost)['retry_ms'], 1,
          reason: 'section 49: 24 999 ms after the last admitted line is '
              'RATE_LIMITED with retry_ms 1; got ${_d(almost)}');
      await expectNoSay(g, because: 'a refused line is not relayed');
      r.advance(const Duration(milliseconds: 1));
      await admit(r, h, <_Seat>[g], _ok, because: 'at +25000 ms exactly');
    });

    _scenario('a RATE_LIMITED line does not move the clock', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], _ok, because: 'first');
      for (int i = 0; i < 4; i++) {
        r.advance(const Duration(seconds: 5));
        expectErr(await r.say(h, _ok), 'RATE_LIMITED',
            because: 'refusal $i at +${(i + 1) * 5} s');
      }
      r.advance(const Duration(seconds: 5));
      await admit(r, h, <_Seat>[g], _ok,
          because: '25 s after the ADMITTED line, not after the refusals');
    });

    _scenario('the cadence is per seat: the other seat speaks at once',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], _ok, because: 'host');
      await admit(r, g, <_Seat>[h], _ok, because: 'guest, same instant');
    });

    _scenario(
        'the cadence is kept by seat token: a resume on a new socket '
        'does not reset it', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, g, <_Seat>[h], _ok, because: 'before the resume');
      await r.resumeOn(g);
      r.advance(const Duration(seconds: 5));
      final Map<String, Object?> f = await r.say(g, _ok);
      expectErr(f, 'RATE_LIMITED',
          because: 'rule 5: kept per seat token, so a resume does not reset');
      expect(_d(f)['retry_ms'], 20000, reason: 'got ${_d(f)}');
      await h.c.sync();
    });

    _scenario('a blocked line does not delay the next clean one',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      expectBlocked(await r.say(h, _bad),
          state: 'warned', until: null, because: 'first block');
      await admit(r, h, <_Seat>[g], _ok,
          because: 'rule 5: a CHAT_BLOCKED line does not move the clock, so '
              'a clean line at the same instant is admitted');
    });

    _scenario(
        'a blocked line 60 s after an admitted one does not restart '
        'the minute', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], _ok, because: 'clean at t=0');
      r.advance(_s60);
      expectBlocked(await r.say(h, _bad),
          state: 'warned', until: null, because: 'block 1 at t=60 s');
      await admit(r, h, <_Seat>[g], _ok,
          because: 'rule 5: the clock runs from the last ADMITTED line (t=0), '
              'so a clean line right after the blocked one at t=60 s is '
              'admitted; a blocked line that moved the clock would make '
              'this RATE_LIMITED');
    });

    _scenario(
        'the cadence runs before the filter: a blocked line inside the '
        'minute is RATE_LIMITED and counts nothing', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, h, <_Seat>[g], _ok, because: 'first');
      r.advance(const Duration(seconds: 5));
      final Map<String, Object?> f = await r.say(h, _bad);
      expectErr(f, 'RATE_LIMITED',
          because: 'rule 5: sits before the filter so a flood does not run '
              'it');
      r.advance(const Duration(seconds: 55));
      final Map<String, Object?> b = await r.say(h, _bad);
      expectBlocked(b,
          state: 'warned',
          until: null,
          because: 'the refused line did not count: this is the first block');
    });

    _scenario('RATE_LIMITED of emote does not gain retry_ms', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      h.c.send('emote', <String, Object?>{'emote': 'hi'});
      await h.c.untilType('emote');
      await g.c.untilType('emote');
      r.advance(const Duration(milliseconds: 1000));
      final String id = h.c.send('emote', <String, Object?>{'emote': 'hi'});
      final Map<String, Object?> f = await h.c.answerTo(id);
      expectErr(f, 'RATE_LIMITED', because: 'emote inside 3000 ms');
      expect(_d(f).containsKey('retry_ms'), isFalse,
          reason: 'rule 5: retry_ms is gained for say only; got ${_d(f)}');
    });

    _scenario('the same message id sent twice is relayed once', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      final String id = h.c
          .send('say', <String, Object?>{'text': _ok}, id: 'replay-say-0001');
      expectSayPush(await h.c.next(),
          seat: h.seat, text: _ok, re: id, because: 'first copy');
      expectSayPush(await g.c.next(),
          seat: h.seat, text: _ok, re: null, because: 'first copy, other');
      h.c.send('say', <String, Object?>{'text': _ok}, id: 'replay-say-0001');
      final Map<String, Object?> second = await h.c.next();
      expectErr(second, 'RATE_LIMITED',
          because: 'a replayed say is a second say inside the minute');
      await expectNoSay(g, because: 'the replay is not relayed');
    });
  });

  // -------------------------------------------------------------------
  group('rule 9: the answer', () {
    _scenario(
        'the push reaches the sender with re and the other seat '
        'without, with seat and text only', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await admit(r, g, <_Seat>[h], 'hello there',
          because: 'guest speaks to host');
    });

    _scenario(
        'a say reaches every other attached socket of a three seat '
        'room', (_Rig r) async {
      final _Seat h = await r.create(install: r.freshInstall('h'), players: 3);
      final _Seat g1 = await r.join(h, install: r.freshInstall('g1'));
      final _Seat g2 = await r.join(h, install: r.freshInstall('g2'));
      // g1 was already seated, so it holds the player_joined of g2.
      await g1.c.sync();
      await admit(r, g1, <_Seat>[h, g2], 'hello table', because: 'three seats');
    });

    _scenario('two seats speaking at the same moment: both lines reach both',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      final String hid =
          h.c.send('say', <String, Object?>{'text': 'from the host'});
      final String gid =
          g.c.send('say', <String, Object?>{'text': 'from the guest'});
      final List<Map<String, Object?>> atH = <Map<String, Object?>>[
        await h.c.next(),
        await h.c.next(),
      ];
      final List<Map<String, Object?>> atG = <Map<String, Object?>>[
        await g.c.next(),
        await g.c.next(),
      ];
      for (final (String, List<Map<String, Object?>>, _Seat) row
          in <(String, List<Map<String, Object?>>, _Seat)>[
        ('host socket', atH, h),
        ('guest socket', atG, g),
      ]) {
        final Map<String, Map<String, Object?>> byText =
            <String, Map<String, Object?>>{
          for (final Map<String, Object?> f in row.$2)
            _d(f)['text']! as String: f,
        };
        expect(byText.keys.toSet(), <String>{'from the host', 'from the guest'},
            reason: '${row.$1}: both lines expected, got ${row.$2}');
        final Map<String, Object?> own =
            byText[row.$3 == h ? 'from the host' : 'from the guest']!;
        expect(own['re'], row.$3 == h ? hid : gid,
            reason: '${row.$1}: its own line carries re');
        final Map<String, Object?> other =
            byText[row.$3 == h ? 'from the guest' : 'from the host']!;
        expect(other.containsKey('re'), isFalse,
            reason: '${row.$1}: the other line carries no re');
      }
    });

    _scenario(
        'the sender closing right after its say does not lose the '
        'relay or hurt the room', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      h.c.send('say', <String, Object?>{'text': 'bye for now'});
      await h.c.close();
      final Map<String, Object?> f = await g.c.untilType('say');
      expect(_d(f)['text'], 'bye for now');
      final Map<String, Object?> back = await r.say(g, 'still here');
      expect(back['t'], 'say',
          reason: 'the other seat can still speak; got $back');
    });

    _scenario('a say changes no room seq and is not in the snapshot',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      Future<Map<String, Object?>> snapshot() async {
        final _C c = await r.open();
        c.send(
            'resume', <String, Object?>{'code': h.code, 'seat_token': h.token});
        await c.untilType('seat_assigned');
        final Map<String, Object?> room = await c.untilType('room');
        await c.sync();
        h.c = c;
        return room;
      }

      final Map<String, Object?> before = await snapshot();
      await admit(r, g, <_Seat>[h], 'a line for the room',
          because: 'between two snapshots');
      final Map<String, Object?> after = await snapshot();
      expect(_d(after)['seq'], _d(before)['seq'],
          reason: 'rule 9: a say is not state; the room seq must be the '
              'same before (${_d(before)['seq']}) and after '
              '(${_d(after)['seq']})');
      expect(jsonEncode(after).contains('a line for the room'), isFalse,
          reason: 'rule 9: the snapshot does not hold the text');
    });

    _scenario(
        'a socket that was not attached never receives a say, and '
        'resume replays nothing', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await g.c.close();
      await h.c.untilType('presence');
      final Map<String, Object?> f = await r.say(h, 'while you were away');
      expect(f['t'], 'say', reason: 'the host is admitted; got $f');
      final _C c = await r.open();
      c.send(
          'resume', <String, Object?>{'code': g.code, 'seat_token': g.token});
      final List<Map<String, Object?>> frames = <Map<String, Object?>>[
        await c.next(),
        await c.next(),
        ...await c.sync(),
      ];
      expect(frames.where((Map<String, Object?> x) => x['t'] == 'say'), isEmpty,
          reason: 'rule 9: nothing replays a say on resume; got $frames');
      expect(jsonEncode(frames).contains('while you were away'), isFalse,
          reason: 'the text is in no frame of the resume');
    });

    _scenario('the game_log answer holds no say entry', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await startGame(h, g);
      await admit(r, g, <_Seat>[h], 'a line in the game',
          because: 'before game_log');
      final String id = h.c.send('game_log', <String, Object?>{});
      final List<Map<String, Object?>> entries = <Map<String, Object?>>[];
      int seen = 0;
      int? parts;
      while (parts == null || seen < parts) {
        final Map<String, Object?> part = await h.c.answerTo(id);
        expect(part['t'], 'game_log', reason: 'got ${part['t']}');
        parts = _d(part)['parts']! as int;
        seen += 1;
        for (final Object? e in _d(part)['frames']! as List<Object?>) {
          entries.add(e! as Map<String, Object?>);
        }
      }
      expect(entries.any((Map<String, Object?> e) => e['t'] == 'game_started'),
          isTrue,
          reason: 'the log is not empty, so "no say" means something');
      for (final Map<String, Object?> e in entries) {
        expect(e['t'], isNot('say'), reason: 'rule 9: not in game_log; got $e');
      }
      expect(jsonEncode(entries).contains('a line in the game'), isFalse,
          reason: 'rule 9: the text is not in the game_log answer');
    });
  });

  // -------------------------------------------------------------------
  group('rules 4, 7 and 8: the mute and the ladder', () {
    _scenario(
        'the whole ladder, block by block, with the exact state and '
        'until of each', (_Rig r) async {
      final String a = r.freshInstall('ladder');
      final (_Seat h, _Seat g) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('other'));

      // Block 1: warned, nothing muted.
      final Map<String, Object?> b1 = await r.say(h, _bad);
      expectBlocked(b1,
          state: 'warned', until: null, because: 'block 1 (level 0 to 1)');
      expect(b1['re'], isNotNull, reason: 'CHAT_BLOCKED answers the request');
      await expectNoSay(g, because: 'block 1 is relayed to no one');
      await expectNoSay(h, because: 'block 1 gives the sender no say push');
      await admit(r, h, <_Seat>[g], _ok,
          because: 'level 1 mutes nothing: a clean line is admitted');

      // Block 2: 10 minutes.
      r.advance(_s60);
      final int u2 = r.nowMs + _min10.inMilliseconds;
      expectBlocked(await r.say(h, _bad),
          state: 'muted', until: u2, because: 'block 2 mutes 10 minutes');
      await expectNoSay(g, because: 'block 2 is relayed to no one');

      // While muted: CHAT_MUTED, the text is not examined, nothing counts.
      expectMuted(await r.say(h, _ok),
          state: 'muted', until: u2, because: 'a clean line while muted');
      expectMuted(await r.say(h, _bad),
          state: 'muted',
          until: u2,
          because: 'a blocked line while muted: not examined, not counted');
      r.advance(const Duration(milliseconds: 599999));
      expectMuted(await r.say(h, _ok),
          state: 'muted',
          until: u2,
          because: '1 ms before the mute ends (mute_until is still ahead)');
      // The other install is not muted.
      await admit(r, g, <_Seat>[h], _ok,
          because: 'a different install is not muted');
      r.advance(const Duration(milliseconds: 1));
      expect(r.nowMs, u2, reason: 'setup: the clock is on mute_until');
      await admit(r, h, <_Seat>[g], _ok,
          because: 'unmute at the exact ms: mute_until is no longer ahead');

      // Block 3: 1 hour. If the two blocked lines sent while muted had
      // counted, this would be a 24 hour block.
      r.advance(_s60);
      final int u3 = r.nowMs + _h1.inMilliseconds;
      expectBlocked(await r.say(h, _bad),
          state: 'muted',
          until: u3,
          because: 'block 3 mutes 1 hour (lines sent while muted counted '
              'nothing)');
      r.advance(Duration(milliseconds: _h1.inMilliseconds - 1));
      expectMuted(await r.say(h, _ok),
          state: 'muted', until: u3, because: '1 ms before the hour ends');
      r.advance(const Duration(milliseconds: 1));
      await admit(r, h, <_Seat>[g], _ok, because: 'unmuted at the exact ms');

      // Block 4: 24 hours.
      r.advance(_s60);
      final int u4 = r.nowMs + _h24.inMilliseconds;
      expectBlocked(await r.say(h, _bad),
          state: 'muted', until: u4, because: 'block 4 mutes 24 hours');
      r.advance(Duration(milliseconds: _h24.inMilliseconds - 1));
      expectMuted(await r.say(h, _ok),
          state: 'muted', until: u4, because: '1 ms before 24 hours end');
      r.advance(const Duration(milliseconds: 1));
      await admit(r, h, <_Seat>[g], _ok, because: 'unmuted at the exact ms');

      // Block 5: off for good.
      r.advance(_s60);
      expectBlocked(await r.say(h, _bad),
          state: 'off', until: null, because: 'block 5 sets chat_off');
      expectMuted(await r.say(h, _ok),
          state: 'off', until: null, because: 'a clean line while off');
      expectMuted(await r.say(h, _bad),
          state: 'off', until: null, because: 'a blocked line while off');
      r.advance(const Duration(days: 3));
      expectMuted(await r.say(h, _ok),
          state: 'off', until: null, because: 'three days later, still off');
      // The other install still speaks.
      await admit(r, g, <_Seat>[h], _ok, because: 'the other install');
    });

    _scenario('the answer of a blocked line names no word and no text',
        (_Rig r) async {
      final (_Seat h, _) = await r.pair();
      final Map<String, Object?> f = await r.say(h, 'you fuck plumbago');
      expectErr(f, 'CHAT_BLOCKED', because: 'blocked line');
      final String wire = jsonEncode(f).toLowerCase();
      for (final String part in <String>['fuck', 'plumbago', 'you fuck']) {
        expect(wire.contains(part), isFalse,
            reason: 'rule 7: nothing about which word is returned, and the '
                'text is not echoed; "$part" is in $wire');
      }
      expect(
          _d(f)
              .keys
              .toSet()
              .difference(<String>{'code', 'message', 'state', 'until'}),
          isEmpty,
          reason: 'rule 7: d carries state and until; got ${_d(f)}');
    });

    _scenario('a blocked line is relayed to no one, in a three seat room',
        (_Rig r) async {
      final _Seat h = await r.create(install: r.freshInstall('h'), players: 3);
      final _Seat g1 = await r.join(h, install: r.freshInstall('g1'));
      final _Seat g2 = await r.join(h, install: r.freshInstall('g2'));
      expectErr(await r.say(g1, _bad), 'CHAT_BLOCKED', because: 'blocked');
      await expectNoSay(h, because: 'host');
      await expectNoSay(g2, because: 'other guest');
      await expectNoSay(g1, because: 'sender');
    });

    _scenario('emote still works while muted and while off', (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await r.climb(h, 2);
      h.c.send('emote', <String, Object?>{'emote': 'hi'});
      final Map<String, Object?> mine = await h.c.untilType('emote');
      expect(_d(mine)['emote'], 'hi', reason: 'emote while muted');
      final Map<String, Object?> theirs = await g.c.untilType('emote');
      expect(_d(theirs)['seat'], h.seat);
      // Up to off.
      r.advanceTo(r.nowMs + _min10.inMilliseconds);
      await r.climb(h, 3);
      r.advance(const Duration(seconds: 5));
      expectMuted(await r.say(h, _ok),
          state: 'off', until: null, because: 'chat is off');
      h.c.send('emote', <String, Object?>{'emote': 'good_game'});
      final Map<String, Object?> again = await h.c.untilType('emote');
      expect(_d(again)['emote'], 'good_game', reason: 'emote while off');
    });

    _scenario('a muted seat can still play: ping and a clean resume work',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      await r.climb(h, 2);
      await r.resumeOn(h);
      expectMuted(await r.say(h, _ok),
          state: 'muted',
          until: r.nowMs + _min10.inMilliseconds,
          because: 'after a resume the same install is still muted');
      await g.c.sync();
    });

    _scenario('the ladder survives a new seat token and a new room',
        (_Rig r) async {
      final String a = r.freshInstall('survivor');
      final (_Seat h, _Seat g) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      final Map<String, Object?> last = await r.climb(h, 2);
      final int u2 = last['until']! as int;
      // The install gives up its seat as a player does (section 43 item 3).
      h.c.send('leave_room', <String, Object?>{});
      await h.c.untilType('player_left');
      await r.closeClients();
      final _Seat h2 = await r.create(install: a);
      expect(h2.token, isNot(h.token), reason: 'setup: a new seat token');
      expectMuted(await r.say(h2, _ok),
          state: 'muted',
          until: u2,
          because: 'a new room and a new seat token, same install');
      // Joining as a guest by code with that install is the same install;
      // the install first gives up the seat it holds (section 43 item 3).
      h2.c.send('leave_room', <String, Object?>{});
      await h2.c.untilType('player_left');
      final _Seat other = await r.create(install: r.freshInstall('o'));
      final _Seat joined = await r.join(other, install: a);
      expectMuted(await r.say(joined, _ok),
          state: 'muted',
          until: u2,
          because: 'the same install as a guest in somebody else\'s room');
      expect(g.seat, isNotNull);
    });

    _scenario('the ladder survives a server restart (file reloaded)',
        (_Rig r) async {
      final String a = r.freshInstall('restart');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      final Map<String, Object?> last = await r.climb(h, 2);
      final int u2 = last['until']! as int;
      await r.fileText(
          ready: (String t) => t.contains(_hmacHex(_salt, 'chat:$a')));
      await r.restart();
      final _Seat h2 = await r.create(install: a);
      expectMuted(await r.say(h2, _ok),
          state: 'muted',
          until: u2,
          because: 'new registry over the same directory, same install');
      // The count continued: the next block after the mute is block 3.
      r.advanceTo(u2);
      r.advance(_s60);
      final int u3 = r.nowMs + _h1.inMilliseconds;
      expectBlocked(await r.say(h2, _bad),
          state: 'muted',
          until: u3,
          because: 'level 2 was reloaded, so the next block is block 3 (1 h)');
      await r.fileText(ready: (String t) => t.contains('$u3'));
      await r.restart();
      final _Seat h3 = await r.create(install: a);
      expectMuted(await r.say(h3, _ok),
          state: 'muted',
          until: u3,
          because: 'a second restart, the 1 hour mute is reloaded');
    });

    _scenario('off survives a restart', (_Rig r) async {
      final String a = r.freshInstall('offrestart');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.climb(h, 5);
      await r.fileText(
          ready: (String t) => t.contains(_hmacHex(_salt, 'chat:$a')));
      await r.restart();
      final _Seat h2 = await r.create(install: a);
      expectMuted(await r.say(h2, _ok),
          state: 'off', until: null, because: 'chat_off survives a restart');
    });

    _scenario('in-memory ladder when no directory is set (tests, dev)',
        (_Rig r) async {
      final (_Seat h, _) = await r.pair();
      final Map<String, Object?> last = await r.climb(h, 2);
      expect(last['state'], 'muted',
          reason: 'the ladder works with no directory');
      expect(r.chatFile.existsSync(), isFalse,
          reason: 'rule 10: no directory, nothing on disk; found '
              '${r.dir.listSync()}');
    }, persist: false);
  });

  // -------------------------------------------------------------------
  group('rule 8: ageing', () {
    // AMBIGUITY: "older than 30 days" and "after 365 days" are read as
    // strictly older, so the cases sit one second either side of the
    // boundary and never on it.

    _scenario(
        'level 1 younger than 30 days does not drop: the next block '
        'is block 2', (_Rig r) async {
      final String a = r.freshInstall('age29');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      expectBlocked(await r.say(h, _bad),
          state: 'warned', until: null, because: 'block 1');
      await r.age(const Duration(days: 29, hours: 23));
      final _Seat h2 = await r.create(install: a);
      expectBlocked(await r.say(h2, _bad),
          state: 'muted',
          until: r.nowMs + _min10.inMilliseconds,
          because: '29 days 23 hours later the record is still level 1');
    });

    _scenario(
        'level 1 older than 30 days drops to 0: the next block is '
        'warned again', (_Rig r) async {
      final String a = r.freshInstall('age31');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      expectBlocked(await r.say(h, _bad),
          state: 'warned', until: null, because: 'block 1');
      await r.age(const Duration(days: 30, seconds: 1));
      final _Seat h2 = await r.create(install: a);
      expectBlocked(await r.say(h2, _bad),
          state: 'warned',
          until: null,
          because: '30 days and 1 s later level 1 dropped to 0');
    });

    _scenario('level 2 drops one level, not two: the next block is block 2',
        (_Rig r) async {
      final String a = r.freshInstall('age2');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.climb(h, 2);
      await r.age(const Duration(days: 30, minutes: 11));
      final _Seat h2 = await r.create(install: a);
      expectBlocked(await r.say(h2, _bad),
          state: 'muted',
          until: r.nowMs + _min10.inMilliseconds,
          because: 'level 2 dropped to 1 after 30 days, so this block makes '
              'level 2 again (10 minutes), not level 3 (1 hour) and not a '
              'warning');
    });

    _scenario('level 3 drops one level: the next block is block 3 again',
        (_Rig r) async {
      final String a = r.freshInstall('age3');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.climb(h, 3);
      await r.age(const Duration(days: 31, hours: 2));
      final _Seat h2 = await r.create(install: a);
      expectBlocked(await r.say(h2, _bad),
          state: 'muted',
          until: r.nowMs + _h1.inMilliseconds,
          because: 'level 3 dropped to 2, so this block is block 3 (1 hour), '
              'not block 4 (24 hours)');
    });

    _scenario('level 4 drops one level: the next block is block 4 again',
        (_Rig r) async {
      final String a = r.freshInstall('age4');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.climb(h, 4);
      await r.age(const Duration(days: 32));
      final _Seat h2 = await r.create(install: a);
      expectBlocked(await r.say(h2, _bad),
          state: 'muted',
          until: r.nowMs + _h24.inMilliseconds,
          because: 'level 4 dropped to 3, so this block is block 4 (24 '
              'hours), not block 5 (off)');
    });

    _scenario('off is still off after 364 days and is 0 after 365',
        (_Rig r) async {
      final String a = r.freshInstall('off365');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.climb(h, 5);
      await r.age(const Duration(days: 364));
      final _Seat h2 = await r.create(install: a);
      expectMuted(await r.say(h2, _ok),
          state: 'off',
          until: null,
          because: '364 days after the fifth block: off for good');
      await r.age(const Duration(days: 1, seconds: 1));
      final _Seat h3 = await r.create(install: a);
      await admit(r, h3, <_Seat>[], _ok,
          because: '365 days and 1 s after the fifth block: back to 0');
      r.advance(_s60);
      expectBlocked(await r.say(h3, _bad),
          state: 'warned',
          until: null,
          because: 'back at level 0, so the first block warns');
    });

    _scenario('the 30 days run from the last block, not the first',
        (_Rig r) async {
      final String a = r.freshInstall('lastblock');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      expectBlocked(await r.say(h, _bad),
          state: 'warned', until: null, because: 'block 1');
      await r.age(const Duration(days: 20));
      final _Seat h2 = await r.create(install: a);
      expectBlocked(await r.say(h2, _bad),
          state: 'muted',
          until: r.nowMs + _min10.inMilliseconds,
          because: 'block 2 at day 20');
      await r.age(const Duration(days: 20, minutes: 11));
      final _Seat h3 = await r.create(install: a);
      expectBlocked(await r.say(h3, _bad),
          state: 'muted',
          until: r.nowMs + _h1.inMilliseconds,
          because: '40 days after block 1 but 20 after block 2: no drop, '
              'so this is block 3 (1 hour)');
    });
  });

  // -------------------------------------------------------------------
  group('rule 10: what is kept and what is logged', () {
    _scenario(
        'chat.json holds no text, no raw install, no name, and the '
        'hash is the chat: one', (_Rig r) async {
      final String a = r.freshInstall('filecheck');
      final _Seat h = await r.create(install: a, name: 'Zenobia');
      final _Seat g =
          await r.join(h, install: r.freshInstall('g'), name: 'Quentin');
      await admit(r, h, <_Seat>[g], 'hello zkqwvx friends',
          because: 'a clean line');
      r.advance(_s60);
      await r.say(h, 'fuck you plumbago');
      await r.say(h, 'shit plumbago again');
      final String chatHash = _hmacHex(_salt, 'chat:$a');
      final String text =
          await r.fileText(ready: (String t) => t.contains(chatHash));
      expect(text, isNotEmpty,
          reason: 'rule 10: chat.json must exist in the directory after a '
              'block; directory has ${r.dir.listSync()}');
      expect(() => jsonDecode(text), returnsNormally,
          reason: 'chat.json is JSON; got $text');
      expect(text.contains(chatHash), isTrue,
          reason: 'rule 10: the install is held as HMAC-SHA256 under the '
              'salt with the message prefix "chat:"; hash $chatHash is '
              'not in $text');
      expect(text.contains(_hmacHex(_salt, a)), isFalse,
          reason: 'rule 10: the section 32 hash of the same install must '
              'not appear: the two stores never share a key');
      for (final String forbidden in <String>[
        a,
        'zkqwvx',
        'plumbago',
        'hello',
        'fuck',
        'shit',
        'Zenobia',
        'Quentin',
        h.linkId,
        h.token,
      ]) {
        expect(text.contains(forbidden), isFalse,
            reason: 'rule 10: chat.json holds no text, raw install, name, '
                'room link or token; found "$forbidden" in $text');
      }
      for (final FileSystemEntity e in r.dir.listSync()) {
        final String base = e.path.split('/').last;
        expect(base.endsWith('.tmp'), isFalse,
            reason: 'the temporary file is renamed away; found $base');
      }
    });

    _scenario(
        'the chat hash differs from the section 32 hash of the same '
        'install', (_Rig r) async {
      final String a = r.freshInstall('twohash');
      expect(_hmacHex(_salt, 'chat:$a'), isNot(_hmacHex(_salt, a)),
          reason: 'setup: the two keys differ by construction');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.say(h, _bad);
      final String text = await r.fileText(
          ready: (String t) => t.contains(_hmacHex(_salt, 'chat:$a')));
      expect(text.contains(_hmacHex(_salt, 'chat:$a')), isTrue,
          reason: 'the chat: hash is stored');
      expect(text.contains(_hmacHex(_salt, a)), isFalse,
          reason: 'the plain hash (the section 32 key) is not stored here');
    });

    _scenario(
        'a session with a blocked line logs neither the text nor the '
        'install, and logs chat_block', (_Rig r) async {
      final String a = r.freshInstall('logsession');
      final (_Seat h, _Seat g) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await admit(r, g, <_Seat>[h], 'hello zkqwvx sunflower', because: 'clean');
      final Map<String, Object?> b = await r.say(h, 'fuck you plumbago');
      expectErr(b, 'CHAT_BLOCKED', because: 'blocked');
      await r.say(h, 'shit plumbago');
      r.advance(_s60);
      await r.say(h, 'fuck plumbago');
      r.advance(const Duration(days: 1));
      await r.say(h, '');
      await r.say(h, 'x' * 90);
      final String joined = r.logs.join('\n');
      expect(joined.contains('chat_block'), isTrue,
          reason: 'rule 10: the log line for a blocked line is chat_block; '
              'log was:\n$joined');
      for (final String line
          in r.logs.where((String l) => l.contains('chat_block'))) {
        expect(RegExp(r'\d').hasMatch(line), isTrue,
            reason: 'chat_block carries the level; got "$line"');
      }
      for (final String forbidden in <String>[
        'zkqwvx',
        'sunflower',
        'plumbago',
        'fuck you',
        'fuck plumbago',
        'xxxxxxxx',
        a,
        _hmacHex(_salt, a),
        _hmacHex(_salt, 'chat:$a'),
      ]) {
        expect(joined.contains(forbidden), isFalse,
            reason: 'rule 10: the log carries no text and no install, in '
                'whole or in part; found "$forbidden" in:\n$joined');
      }
    });

    _scenario('error frames of refused lines carry no part of the text',
        (_Rig r) async {
      final (_Seat h, _Seat g) = await r.pair();
      r.sentTexts.add('plumbago zkqwvx');
      final List<Map<String, Object?>> frames = <Map<String, Object?>>[
        await r.say(h, 'plumbago zkqwvx \u202e'),
        await r.say(h, 'x' * 90 + ' plumbago'),
        await r.say(h, 'fuck plumbago zkqwvx'),
      ];
      r.advance(_s1);
      frames.add(await r.say(h, 'fuck plumbago zkqwvx'));
      await admit(r, g, <_Seat>[h], 'sunflower zkqwvx', because: 'clean');
      r.advance(const Duration(seconds: 5));
      frames.add(await r.say(g, 'sunflower zkqwvx'));
      for (final Map<String, Object?> f in frames) {
        expect(f['t'], 'error', reason: 'setup: every one is an error: $f');
        final String wire = jsonEncode(f);
        for (final String part in <String>['plumbago', 'zkqwvx', 'sunflower']) {
          expect(wire.contains(part), isFalse,
              reason: 'rule 10: no error message carries the text, in whole '
                  'or in part; "$part" is in $wire');
        }
      }
    });
  });

  // -------------------------------------------------------------------
  group('rule 10: the store itself', () {
    test(
        'a directory without a salt refuses to start and names the '
        'variable', () {
      final Directory d = Directory.systemTemp.createTempSync('c748_nosalt_');
      addTearDown(() => d.deleteSync(recursive: true));
      final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 5));
      for (final String? salt in <String?>[
        null,
        '',
        'short-salt',
        'x' * 31,
        '${'x' * 40} y',
        '${'x' * 40}\n',
      ]) {
        Object? thrown;
        try {
          ChatStore(clock: clock, dir: d.path, salt: salt);
        } on Object catch (e) {
          thrown = e;
        }
        expect(thrown, isNotNull,
            reason: 'section 32 item 11 via rule 10: a directory with the '
                'salt ${salt == null ? 'unset' : '"$salt"'} must refuse to '
                'start');
        expect(thrown.toString(), contains('LUDO_STRIKE_SALT'),
            reason: 'the refusal says which variable is wrong; got '
                '$thrown');
      }
    });

    test('no directory and no salt is an in-memory store', () {
      final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 5));
      expect(() => ChatStore(clock: clock), returnsNormally,
          reason: 'rule 10: LUDO_STRIKE_DIR unset = in memory only');
    });

    _scenario(
        'a chat.json that does not parse is renamed aside and the '
        'server starts empty', (_Rig r) async {
      await r.closeClients();
      await r.server.close();
      r.chatFile.writeAsStringSync('this is {not json');
      await r.boot();
      final List<String> names = r.dir
          .listSync()
          .map((FileSystemEntity e) => e.path.split('/').last)
          .toList();
      expect(
          names.any((String n) => RegExp(r'^chat\.json\.bad-\d+$').hasMatch(n)),
          isTrue,
          reason: 'section 32 item 11: an unparsable file is renamed '
              'chat.json.bad-<epoch ms>; directory holds $names');
      final (_Seat h, _) = await r.pair();
      expectBlocked(await r.say(h, _bad),
          state: 'warned',
          until: null,
          because: 'the store started empty, so this is block 1');
    }, checkLogs: false);

    _scenario(
        'chat.json and strikes.json are separate files in one '
        'directory', (_Rig r) async {
      final String a = r.freshInstall('twofiles');
      final (_Seat h, _) =
          await r.pair(hostInstall: a, guestInstall: r.freshInstall('g'));
      await r.say(h, _bad);
      await r.fileText(
          ready: (String t) => t.contains(_hmacHex(_salt, 'chat:$a')));
      final File strikes = File('${r.dir.path}/strikes.json');
      if (strikes.existsSync()) {
        expect(strikes.readAsStringSync().contains(_hmacHex(_salt, 'chat:$a')),
            isFalse,
            reason: 'the chat ladder is not in the strike store');
      }
    });
  });
}

/// A clean line of exactly [n] code points, no spaces at either end.
String _long(int n) {
  const String words = 'the quick brown fox jumps over the lazy dog ';
  final StringBuffer b = StringBuffer();
  while (b.length < n) {
    b.write(words);
  }
  String s = b.toString().substring(0, n);
  if (s.endsWith(' ')) {
    s = '${s.substring(0, n - 1)}x';
  }
  return s;
}
