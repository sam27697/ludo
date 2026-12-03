// Order 736t: wire tests for `docs/PROTOCOL.md` section 39 (the player's
// country), written from the section and the interfaces of order 736, not
// from the implementation. Real WebSockets against a real, running
// `WireServer` behind a trusted proxy: each client dials with an
// `X-Forwarded-For` header, the way `client_ip_test.dart` does, so each one
// "comes from" the address its test gives it (section 7).
//
// The table is `test/fixtures/geo/country_fixture.csv` (nine good rows, see
// `c736_geo_country_test.dart`). The addresses used here and their codes:
//
//   192.0.2.10     AA   country A, the host
//   198.51.100.20  BB   country B, the guest
//   203.0.113.30   CC   country C, a resuming guest or a knocker
//   10.9.9.9       none (in no range)
//   203.0.115.5    ZZ   (DB-IP's reserved code, answers null)
//
// Message names and payloads relied on, from the sections they come from:
//   section 31 item 2: `join_room` `{ name, link }` or `{ name, code }`.
//   section 31 item 3: with guest approval on, a typed-code `join_room`
//     answers `knock_pending` and the host gets `knock`; the snapshot's
//     `knocks` is shown to the host only.
//   section 31 item 4: `answer_knock` `{ knock_id, accept }`; accept gives
//     the knocker `seat_assigned` then `room`, everyone else `player_joined`.
//   section 31 item 5: `set_guest_approval` `{ enabled }`, answered by a
//     `room` broadcast with `seq` (used here to make the server send every
//     seat a fresh snapshot).
//   section 34 item 2: `play_computer` `{ name, players: 2|4 }`.
//   section 2 / 15: `resume` `{ code, seat_token }`.
//
// Waiting: nothing sleeps. Every read is a ping barrier (`settle`): the
// server answers frames on one socket in order, so every frame queued for
// that socket before the pong is read before it returns. A failure names the
// scenario and the command that re-runs it; there is no seed, the only
// randomness is the dice of the one full game, which is played by whichever
// face the server draws and is not asserted on.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/src/geo_country.dart';
import 'package:test/test.dart';

import 'support/wire_harness.dart';

const String _file = 'test/c736_country_wire_test.dart';

/// Relative to the package root, or to the repository root when the runner
/// starts there, as CI does.
String get _fixturePath {
  const String local = 'test/fixtures/geo/country_fixture.csv';
  return File(local).existsSync() ? local : 'packages/ludo_server/$local';
}

const int _goodRows = 9;

const String _ipA = '192.0.2.10';
const String _ipB = '198.51.100.20';
const String _ipC = '203.0.113.30';
const String _ipNone = '10.9.9.9';
const String _ipZz = '203.0.115.5';

/// Fake time between two actions of the played game, past the one-second
/// window of the per-connection message limit.
const Duration _stepGap = Duration(milliseconds: 1100);

String _repro(String name) =>
    'scenario: "$name". Re-run from packages/ludo_server: '
    'dart test $_file -N "$name"';

/// A well-formed `install` (section 31 item 2: 16 to 64 characters of
/// `[A-Za-z0-9_-]`) that differs per client address.
String _install(String ip) =>
    'c736-install-${ip.replaceAll(RegExp('[^0-9]'), '-')}';

GeoCountryTable _table() {
  final File f = File(_fixturePath);
  if (!f.existsSync()) {
    throw TestFailure('fixture $_fixturePath not found from '
        '${Directory.current.path}; run from packages/ludo_server');
  }
  return GeoCountryTable.parse(f.readAsStringSync());
}

// ---------------------------------------------------------------------
// A real client that dials with a forwarded address
// ---------------------------------------------------------------------

class _Client {
  _Client._(this.ip, this._socket) {
    _socket.listen((Object? data) {
      final String text = data! as String;
      raw.add(text);
      final Map<String, Object?> frame =
          jsonDecode(text) as Map<String, Object?>;
      if (frame['t'] == 'pong') {
        _pongs.remove(frame['re'])?.complete();
        return;
      }
      _pending.add(frame);
    }, onDone: () {
      closed = true;
      for (final Completer<void> c in _pongs.values) {
        if (!c.isCompleted) {
          c.completeError(StateError('socket closed before pong'));
        }
      }
    });
  }

  final String ip;
  final WebSocket _socket;
  final List<String> raw = <String>[];
  final List<Map<String, Object?>> _pending = <Map<String, Object?>>[];
  final Map<String, Completer<void>> _pongs = <String, Completer<void>>{};
  int _n = 0;
  bool closed = false;

  static Future<_Client> connect(Uri uri, String ip) async {
    final WebSocket s = await WebSocket.connect(
      uri.toString(),
      headers: <String, String>{'X-Forwarded-For': ip},
    );
    return _Client._(ip, s);
  }

  String send(String type, Map<String, Object?> d) {
    final String id =
        'c736-$ip-${++_n}'.replaceAll(RegExp('[^A-Za-z0-9_-]'), '-');
    _socket.add(
        jsonEncode(<String, Object?>{'v': 1, 't': type, 'id': id, 'd': d}));
    return id;
  }

  /// Sends a ping and returns every frame that arrived before the pong.
  Future<List<Map<String, Object?>>> settle() async {
    final String id = send('ping', <String, Object?>{});
    final Completer<void> c = Completer<void>();
    _pongs[id] = c;
    await c.future.timeout(const Duration(seconds: 5), onTimeout: () {
      throw TestFailure('no pong for $id from the client at $ip within 5s; '
          'frames so far: $_pending');
    });
    final List<Map<String, Object?>> out =
        List<Map<String, Object?>>.of(_pending);
    _pending.clear();
    return out;
  }

  Future<void> close() async {
    if (_socket.readyState == WebSocket.open) {
      await _socket.close();
    }
  }
}

Map<String, Object?> _d(Map<String, Object?> f) =>
    (f['d'] ?? <String, Object?>{}) as Map<String, Object?>;

Map<String, Object?> _one(List<Map<String, Object?>> frames, String type,
    {String? who}) {
  final List<Map<String, Object?>> hits =
      frames.where((Map<String, Object?> f) => f['t'] == type).toList();
  if (hits.isEmpty) {
    throw TestFailure(
        'expected a "$type" frame${who == null ? '' : ' for $who'} '
        'and saw types ${frames.map((Map<String, Object?> f) => f['t']).toList()}');
  }
  return hits.last;
}

Map<String, Object?> _seatIn(Map<String, Object?> room, int seat) {
  final List<Object?> seats = room['seats']! as List<Object?>;
  for (final Object? s in seats) {
    final Map<String, Object?> m = s! as Map<String, Object?>;
    if (m['seat'] == seat) {
      return m;
    }
  }
  throw TestFailure('seat $seat absent from the snapshot seats: $seats');
}

/// Asserts the seat object has the key `country` (always present, section 39
/// item 4) with [expected].
void _expectCountry(Map<String, Object?> seat, String? expected,
    {required String what}) {
  expect(seat.containsKey('country'), isTrue,
      reason: 'section 39 item 4: the key "country" is always present on a '
          'seat object; $what had keys ${seat.keys.toList()}');
  expect(seat['country'], expected,
      reason: 'section 39 item 4: $what should read country $expected, got '
          '${seat['country']} (seat object $seat)');
}

// ---------------------------------------------------------------------
// Rig
// ---------------------------------------------------------------------

class _Rig {
  _Rig(this.name,
      {GeoCountryTable? table,
      bool trusted = true,
      bool automaticTurnExpiry = true})
      : h = ServerHarness.build(
          trustedProxies: trusted ? <String>{'127.0.0.1'} : <String>{},
          geo: table,
          automaticTurnExpiry: automaticTurnExpiry,
        );

  final String name;
  final ServerHarness h;
  final List<_Client> clients = <_Client>[];

  Future<_Client> dial(String ip) async {
    final _Client c = await _Client.connect(h.wsUri, ip);
    clients.add(c);
    return c;
  }

  Future<void> dispose() async {
    for (final _Client c in clients) {
      try {
        await c.close();
      } catch (_) {
        // a socket the server already closed
      }
    }
    await h.close();
  }
}

/// A room with its host created from [ip].
class _Hosted {
  _Hosted(this.client, this.seat, this.token, this.room);

  final _Client client;
  final int seat;
  final String token;
  final Map<String, Object?> room;

  String get code => room['code']! as String;
  String get link => room['link_id']! as String;
}

Future<_Hosted> _create(_Rig r, String ip, {String name = 'Host'}) async {
  final _Client c = await r.dial(ip);
  c.send('create_room', <String, Object?>{'name': name, 'players': 2});
  final List<Map<String, Object?>> frames = await c.settle();
  final Map<String, Object?> sa =
      _d(_one(frames, 'seat_assigned', who: 'host'));
  final Map<String, Object?> room = _d(_one(frames, 'room', who: 'host'));
  return _Hosted(c, sa['seat']! as int, sa['seat_token']! as String, room);
}

class _Joined {
  _Joined(this.client, this.seat, this.token, this.room, this.frames);

  final _Client client;
  final int seat;
  final String token;
  final Map<String, Object?> room;
  final List<Map<String, Object?>> frames;
}

Future<_Joined> _joinBy(
  _Rig r,
  String ip,
  Map<String, Object?> key, {
  String name = 'Guest',
}) async {
  final _Client c = await r.dial(ip);
  c.send('join_room', <String, Object?>{
    'name': name,
    'install': _install(ip),
    ...key,
  });
  final List<Map<String, Object?>> frames = await c.settle();
  final Map<String, Object?> sa =
      _d(_one(frames, 'seat_assigned', who: 'joiner'));
  final Map<String, Object?> room = _d(_one(frames, 'room', who: 'joiner'));
  return _Joined(
      c, sa['seat']! as int, sa['seat_token']! as String, room, frames);
}

/// Has [host] switch guest approval to [enabled] and returns the `room`
/// snapshot each of [others] (and the host) gets back, a fresh snapshot with
/// `seq` on every connected socket (section 31 item 5).
Future<Map<_Client, Map<String, Object?>>> _snapshots(
    _Hosted host, bool enabled, List<_Client> others) async {
  host.client.send('set_guest_approval', <String, Object?>{'enabled': enabled});
  final Map<_Client, Map<String, Object?>> out =
      <_Client, Map<String, Object?>>{};
  for (final _Client c in <_Client>[host.client, ...others]) {
    out[c] = _d(_one(await c.settle(), 'room', who: 'client at ${c.ip}'));
  }
  return out;
}

void _scenario(
  String name,
  Future<void> Function(_Rig r) body, {
  GeoCountryTable? table,
  bool trusted = true,
  bool automaticTurnExpiry = true,
  Timeout? timeout,
}) {
  test(name, () async {
    final _Rig r = _Rig(name,
        table: table ?? _table(),
        trusted: trusted,
        automaticTurnExpiry: automaticTurnExpiry);
    try {
      await r.h.start();
      await body(r);
    } on TestFailure catch (e) {
      throw TestFailure('${e.message}\n${_repro(name)}');
    } on Object catch (e, s) {
      throw TestFailure(
          'scenario died with ${e.runtimeType}: $e\n$s\n${_repro(name)}');
    } finally {
      await r.dispose();
    }
  }, timeout: timeout);
}

// ---------------------------------------------------------------------
// Cases
// ---------------------------------------------------------------------

void main() {
  group('section 39: the country on the wire', () {
    _scenario(
        'W1 host from A, guest by link from B: both snapshots read A and B',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      _expectCountry(_seatIn(host.room, host.seat), 'AA',
          what: 'the host seat in the host\'s own create_room snapshot');

      final _Joined guest = await _joinBy(r, _ipB, <String, Object?>{
        'link': host.link,
      });
      final Map<String, Object?> guestRoom = guest.room;
      _expectCountry(_seatIn(guestRoom, host.seat), 'AA',
          what: 'the host seat in the guest\'s join snapshot');
      _expectCountry(_seatIn(guestRoom, guest.seat), 'BB',
          what: 'the guest seat in the guest\'s join snapshot');

      final List<Map<String, Object?>> hostFrames = await host.client.settle();
      final Map<String, Object?> joined =
          _d(_one(hostFrames, 'player_joined', who: 'host'));
      expect(joined['seat'], guest.seat);
      expect(joined.containsKey('country'), isTrue,
          reason: 'section 39 item 4: player_joined always carries the key '
              '"country"; got ${joined.keys.toList()}');
      expect(joined['country'], 'BB',
          reason: 'section 39 item 4: player_joined to the host carries the '
              'joiner\'s country B; got ${joined['country']}');

      final Map<_Client, Map<String, Object?>> snaps =
          await _snapshots(host, true, <_Client>[guest.client]);
      for (final MapEntry<_Client, Map<String, Object?>> e in snaps.entries) {
        final String who = 'the snapshot at ${e.key.ip}';
        _expectCountry(_seatIn(e.value, host.seat), 'AA',
            what: 'the host seat in $who');
        _expectCountry(_seatIn(e.value, guest.seat), 'BB',
            what: 'the guest seat in $who');
      }
    });

    _scenario(
        'W1b a typed-code join from B reads B and player_joined carries B',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      final _Joined guest = await _joinBy(r, _ipB, <String, Object?>{
        'code': host.code,
      });
      _expectCountry(_seatIn(guest.room, guest.seat), 'BB',
          what: 'the guest seat after a code join');
      final Map<String, Object?> joined =
          _d(_one(await host.client.settle(), 'player_joined', who: 'host'));
      expect(joined['country'], 'BB',
          reason: 'player_joined after a code join; got $joined');
    });

    _scenario(
        'W2 an address in no range and a ZZ address: country null, key present',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipNone);
      _expectCountry(_seatIn(host.room, host.seat), null,
          what: 'the host seat for the address $_ipNone that is in no range');

      final _Joined guest = await _joinBy(r, _ipZz, <String, Object?>{
        'code': host.code,
      });
      _expectCountry(_seatIn(guest.room, guest.seat), null,
          what: 'the guest seat for $_ipZz (ZZ)');
      _expectCountry(_seatIn(guest.room, host.seat), null,
          what: 'the host seat in the guest\'s snapshot');

      final Map<String, Object?> joined =
          _d(_one(await host.client.settle(), 'player_joined', who: 'host'));
      expect(joined.containsKey('country'), isTrue,
          reason: 'section 39 item 4: player_joined carries the key "country" '
              'even when it is null; got keys ${joined.keys.toList()}');
      expect(joined['country'], isNull,
          reason: 'a ZZ address gives null; got ${joined['country']}');

      final Map<_Client, Map<String, Object?>> snaps =
          await _snapshots(host, true, <_Client>[guest.client]);
      for (final MapEntry<_Client, Map<String, Object?>> e in snaps.entries) {
        _expectCountry(_seatIn(e.value, host.seat), null,
            what: 'the host seat in the snapshot at ${e.key.ip}');
        _expectCountry(_seatIn(e.value, guest.seat), null,
            what: 'the guest seat in the snapshot at ${e.key.ip}');
      }
    });

    _scenario(
        'W2b no table at all: every seat has country null with the key present',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      final _Joined guest = await _joinBy(r, _ipB, <String, Object?>{
        'code': host.code,
      });
      _expectCountry(_seatIn(host.room, host.seat), null,
          what: 'the host seat on a server with no table');
      _expectCountry(_seatIn(guest.room, guest.seat), null,
          what: 'the guest seat on a server with no table');
      final Map<String, Object?> joined =
          _d(_one(await host.client.settle(), 'player_joined', who: 'host'));
      expect(joined.containsKey('country') && joined['country'] == null, isTrue,
          reason: 'player_joined with no table: key present, value null; '
              'got $joined');
    }, table: GeoCountryTable.empty());

    _scenario('W3 the guest resumes from country C: the seat still reads B',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      final _Joined guest = await _joinBy(r, _ipB, <String, Object?>{
        'link': host.link,
      });
      await host.client.settle();

      final _Client back = await r.dial(_ipC);
      back.send('resume', <String, Object?>{
        'code': host.code,
        'seat_token': guest.token,
      });
      final List<Map<String, Object?>> frames = await back.settle();
      final Map<String, Object?> room =
          _d(_one(frames, 'room', who: 'resumer'));
      _expectCountry(_seatIn(room, guest.seat), 'BB',
          what: 'the resumed seat in its own snapshot, resumed from $_ipC '
              '(country C) after taking the seat from $_ipB');
      _expectCountry(_seatIn(room, host.seat), 'AA',
          what: 'the host seat in the resumer\'s snapshot');

      final Map<_Client, Map<String, Object?>> snaps =
          await _snapshots(host, true, <_Client>[back]);
      _expectCountry(_seatIn(snaps[host.client]!, guest.seat), 'BB',
          what: 'the resumed seat in the host\'s later snapshot');
    });

    _scenario(
        'W3b the host resumes from country C: the host seat still reads A',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      final _Joined guest = await _joinBy(r, _ipB, <String, Object?>{
        'code': host.code,
      });
      await host.client.settle();

      final _Client back = await r.dial(_ipC);
      back.send('resume', <String, Object?>{
        'code': host.code,
        'seat_token': host.token,
      });
      final Map<String, Object?> room =
          _d(_one(await back.settle(), 'room', who: 'resuming host'));
      _expectCountry(_seatIn(room, host.seat), 'AA',
          what: 'the host seat after a resume from $_ipC');
      _expectCountry(_seatIn(room, guest.seat), 'BB',
          what: 'the guest seat after the host resumed');
    });

    _scenario(
        'W4 a typed-code knock from C: knock push, knock list and the approved seat read C',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      host.client
          .send('set_guest_approval', <String, Object?>{'enabled': true});
      await host.client.settle();

      final _Client knocker = await r.dial(_ipC);
      knocker.send('join_room', <String, Object?>{
        'name': 'Knocker',
        'install': _install(knocker.ip),
        'code': host.code,
      });
      final List<Map<String, Object?>> kf = await knocker.settle();
      final Map<String, Object?> pending =
          _d(_one(kf, 'knock_pending', who: 'knocker'));
      final String knockId = pending['knock_id']! as String;

      final List<Map<String, Object?>> hf = await host.client.settle();
      final Map<String, Object?> push = _d(_one(hf, 'knock', who: 'host'));
      expect(push['knock_id'], knockId);
      expect(push.containsKey('country'), isTrue,
          reason: 'section 39 item 4: the knock push carries the key '
              '"country"; got keys ${push.keys.toList()}');
      expect(push['country'], 'CC',
          reason: 'the knock push carries the knocker\'s country C, not the '
              'host\'s A; got ${push['country']}');

      // The host's snapshot, with the open knock in its list, comes from a
      // resume by the host (section 31 item 3: `knocks` is in the snapshot).
      final _Client host2 = await r.dial(_ipA);
      host2.send('resume', <String, Object?>{
        'code': host.code,
        'seat_token': host.token,
      });
      final Map<String, Object?> snap =
          _d(_one(await host2.settle(), 'room', who: 'resuming host'));
      final List<Object?> knocks = snap['knocks']! as List<Object?>;
      expect(knocks, hasLength(1),
          reason: 'one open knock expected in the host snapshot; got $knocks');
      final Map<String, Object?> entry = knocks.single! as Map<String, Object?>;
      expect(entry.containsKey('country'), isTrue,
          reason: 'section 39 item 4: each knock-list entry carries the key '
              '"country"; got keys ${entry.keys.toList()}');
      expect(entry['country'], 'CC',
          reason: 'the knock list entry carries the knocker\'s country C; '
              'got ${entry['country']}');

      host2.send('answer_knock',
          <String, Object?>{'knock_id': knockId, 'accept': true});
      final List<Map<String, Object?>> after = await knocker.settle();
      final Map<String, Object?> sa =
          _d(_one(after, 'seat_assigned', who: 'approved knocker'));
      final Map<String, Object?> room =
          _d(_one(after, 'room', who: 'approved knocker'));
      final int seat = sa['seat']! as int;
      _expectCountry(_seatIn(room, seat), 'CC',
          what: 'the approved seat, which carries the knock\'s country and '
              'not the host\'s A');
      _expectCountry(_seatIn(room, host.seat), 'AA',
          what: 'the host seat in the approved knocker\'s snapshot');

      final Map<String, Object?> joined =
          _d(_one(await host2.settle(), 'player_joined', who: 'host'));
      expect(joined['seat'], seat);
      expect(joined['country'], 'CC',
          reason: 'player_joined for an approved knock carries the knock\'s '
              'country C; got ${joined['country']}');
    });

    _scenario(
        'W4b a knock from an unknown address carries null with the key present',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      host.client
          .send('set_guest_approval', <String, Object?>{'enabled': true});
      await host.client.settle();
      final _Client knocker = await r.dial(_ipNone);
      knocker.send('join_room', <String, Object?>{
        'name': 'Knocker',
        'install': _install(knocker.ip),
        'code': host.code,
      });
      await knocker.settle();
      final Map<String, Object?> push =
          _d(_one(await host.client.settle(), 'knock', who: 'host'));
      expect(push.containsKey('country') && push['country'] == null, isTrue,
          reason: 'a knock from an address in no range: key present, value '
              'null; got $push');
    });

    _scenario(
        'W5 play_computer from A: the human seat reads A, the computer seat null',
        (_Rig r) async {
      final _Client c = await r.dial(_ipA);
      c.send('play_computer', <String, Object?>{'name': 'Solo', 'players': 2});
      final List<Map<String, Object?>> frames = await c.settle();
      final Map<String, Object?> sa =
          _d(_one(frames, 'seat_assigned', who: 'human'));
      final Map<String, Object?> room = _d(_one(frames, 'room', who: 'human'));
      final int human = sa['seat']! as int;
      _expectCountry(_seatIn(room, human), 'AA',
          what: 'the human seat after play_computer from $_ipA');
      final List<Object?> seats = room['seats']! as List<Object?>;
      int computers = 0;
      for (final Object? s in seats) {
        final Map<String, Object?> m = s! as Map<String, Object?>;
        if (m['seat'] == human) {
          continue;
        }
        computers++;
        expect(m.containsKey('bot'), isTrue,
            reason: 'the other seat should be a computer seat; got $m');
        _expectCountry(m, null, what: 'a computer seat');
      }
      expect(computers, 1,
          reason: 'a 2-seat computer room has one computer seat');
    });

    _scenario(
        'W6 a whole 2-seat game: no received frame carries either client address',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      final _Joined guest = await _joinBy(r, _ipB, <String, Object?>{
        'link': host.link,
      });
      await host.client.settle();
      final Map<int, _Client> bySeat = <int, _Client>{
        host.seat: host.client,
        guest.seat: guest.client,
      };
      final _Game g = _Game(bySeat, () => r.h.clock.advance(_stepGap));
      host.client.send('start_game', <String, Object?>{});
      await g.absorb(<_Client>[host.client, guest.client]);
      await g.playToEnd();
      expect(g.over, isTrue,
          reason: 'the game did not reach game_over within ${g.steps} steps '
              '(turn seat ${g.turnSeat}, phase ${g.phase})');

      final List<String> all = <String>[
        ...host.client.raw,
        ...guest.client.raw,
      ];
      expect(all.length, greaterThan(20),
          reason: 'a whole game should produce many frames; got ${all.length}');
      for (final String ip in <String>[_ipA, _ipB]) {
        final List<String> leaks =
            all.where((String t) => t.contains(ip)).toList();
        expect(leaks, isEmpty,
            reason: 'section 39 item 4: no frame anywhere carries the IP; the '
                'client address $ip appears in ${leaks.length} frames, first: '
                '${leaks.isEmpty ? '' : leaks.first}');
      }
      expect(all.any((String t) => t.contains('"t":"game_over"')), isTrue,
          reason: 'game_over must have been among the frames scanned');
    },
        automaticTurnExpiry: false,
        timeout: const Timeout(Duration(seconds: 120)));

    _scenario(
        'W6b no frame of a lobby with a knock and a computer room carries an address',
        (_Rig r) async {
      final _Hosted host = await _create(r, _ipA);
      host.client
          .send('set_guest_approval', <String, Object?>{'enabled': true});
      await host.client.settle();
      final _Client knocker = await r.dial(_ipC);
      knocker.send('join_room', <String, Object?>{
        'name': 'Knocker',
        'install': _install(knocker.ip),
        'code': host.code,
      });
      await knocker.settle();
      await host.client.settle();
      final _Client solo = await r.dial(_ipB);
      solo.send(
          'play_computer', <String, Object?>{'name': 'Solo', 'players': 2});
      await solo.settle();
      for (final _Client c in r.clients) {
        for (final String ip in <String>[_ipA, _ipB, _ipC]) {
          expect(c.raw.where((String t) => t.contains(ip)), isEmpty,
              reason: 'no frame at ${c.ip} may carry the address $ip');
        }
      }
    });

    _scenario('W7 /health reports geo_rows equal to the table\'s good rows',
        (_Rig r) async {
      final Map<String, Object?> body = await _getJson(r.h, '/health');
      expect(body.containsKey('geo_rows'), isTrue,
          reason: 'section 39 item 5: /health gains geo_rows; got keys '
              '${body.keys.toList()}');
      expect(body['geo_rows'], _goodRows,
          reason:
              'the fixture has $_goodRows good rows; got ${body['geo_rows']}');
      expect(body['status'], 'ok');
    });

    _scenario('W7b /health on a server with no table reports geo_rows 0',
        (_Rig r) async {
      final Map<String, Object?> body = await _getJson(r.h, '/health');
      expect(body['geo_rows'], 0,
          reason: 'section 39 item 5: 0 when no table is loaded; got '
              '${body['geo_rows']} in $body');
    }, table: GeoCountryTable.empty());

    _scenario(
        'W7c /health on a server whose table file is missing reports geo_rows 0',
        (_Rig r) async {
      final Map<String, Object?> body = await _getJson(r.h, '/health');
      expect(body['geo_rows'], 0,
          reason: 'a missing table file is no table: geo_rows 0; got '
              '${body['geo_rows']} in $body');
    },
        table:
            GeoCountryTable.loadFile('test/fixtures/geo/no-such-file.csv.gz'));

    _scenario(
        'W8 /privacy carries the DB-IP attribution and a country flag heading',
        (_Rig r) async {
      final String html = await _getText(r.h, '/privacy');
      expect(html, contains('https://db-ip.com'),
          reason: 'section 39 item 6: the attribution is a link to '
              'https://db-ip.com');
      expect(html, contains('IP geolocation by DB-IP'),
          reason: 'section 39 item 6: the attribution text');
      final RegExp heading =
          RegExp(r'<h[1-6][^>]*>[^<]*country flag', caseSensitive: false);
      expect(heading.hasMatch(html), isTrue,
          reason: 'section 39 item 6: a heading with "country flag" '
              '(case-insensitive) must be on the English page');
      final int recorded =
          html.indexOf('What the server records automatically');
      final Match? flag = heading.firstMatch(html);
      expect(recorded, isNonNegative,
          reason: 'the existing section "What the server records '
              'automatically" should still be on the page');
      expect(flag!.start, greaterThan(recorded),
          reason: 'section 39 item 6: the new section comes after "What the '
              'server records automatically"');
    });

    _scenario('W8b the Arabic /privacy page carries the DB-IP attribution',
        (_Rig r) async {
      final String html = await _getText(r.h, '/privacy?lang=ar');
      expect(html, contains('<html lang="ar" dir="rtl">'),
          reason: '/privacy?lang=ar must be the Arabic page');
      expect(html, contains('https://db-ip.com'),
          reason: 'section 39 item 6: the link, in both languages');
      expect(html, contains('IP geolocation by DB-IP'),
          reason: 'section 39 item 6: the link text stays in English on the '
              'Arabic page');
    });
  });
}

// ---------------------------------------------------------------------
// HTTP
// ---------------------------------------------------------------------

Future<String> _getText(ServerHarness h, String pathAndQuery) async {
  final HttpClient client = HttpClient();
  try {
    final Uri base =
        Uri(scheme: 'http', host: '127.0.0.1', port: h.server.port, path: '/');
    final HttpClientRequest req =
        await client.getUrl(base.resolve(pathAndQuery));
    final HttpClientResponse res =
        await req.close().timeout(const Duration(seconds: 5));
    final String body = await res.transform(utf8.decoder).join();
    expect(res.statusCode, 200,
        reason: 'GET $pathAndQuery answered ${res.statusCode}: $body');
    return body;
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _getJson(ServerHarness h, String path) async =>
    jsonDecode(await _getText(h, path)) as Map<String, Object?>;

// ---------------------------------------------------------------------
// A whole game, played over the wire
// ---------------------------------------------------------------------

/// Plays a started 2-seat game to `game_over` through the sockets alone: the
/// seat on turn rolls, then moves the first token the server accepts. The
/// seat on turn and the phase are read from `game_started`, `turn` and
/// `rolled` frames; a move is tried on the legal list of the last `rolled`
/// first and then on tokens 0..3, so a move that follows a queued face needs
/// no knowledge of the queue.
class _Game {
  _Game(this.bySeat, this.tick);

  final Map<int, _Client> bySeat;

  /// Moves the server's fake clock one step, so the per-connection message
  /// limit of section 7 (30 a second) never meets a whole game's worth of
  /// messages in one frozen instant.
  final void Function() tick;
  int? turnSeat;
  String phase = 'await_roll';
  List<int> legal = <int>[];
  bool over = false;
  int steps = 0;
  final List<String> errors = <String>[];

  Future<List<Map<String, Object?>>> absorb(List<_Client> who) async {
    final List<Map<String, Object?>> all = <Map<String, Object?>>[];
    for (final _Client c in who) {
      final List<Map<String, Object?>> frames = await c.settle();
      all.addAll(frames);
      for (final Map<String, Object?> f in frames) {
        final Map<String, Object?> d = _d(f);
        switch (f['t']) {
          case 'game_started':
            turnSeat = d['turn'] as int?;
            phase = 'await_roll';
            legal = <int>[];
          case 'turn':
            turnSeat = d['seat'] as int?;
            phase = (d['phase'] as String?) ?? 'await_roll';
          case 'rolled':
            final List<Object?> l =
                (d['legal'] as List<Object?>?) ?? <Object?>[];
            legal = l.cast<int>();
            if (legal.isNotEmpty) {
              phase = 'await_move';
            }
          case 'game_over':
            over = true;
        }
      }
    }
    return all;
  }

  Future<void> playToEnd() async {
    final List<_Client> both = bySeat.values.toList();
    while (!over) {
      if (++steps > 4000) {
        throw TestFailure('no game_over after 4000 steps; turn seat '
            '$turnSeat, phase $phase, legal $legal');
      }
      final int? seat = turnSeat;
      if (seat == null || !bySeat.containsKey(seat)) {
        throw TestFailure('no usable turn seat ($seat) at step $steps');
      }
      final _Client actor = bySeat[seat]!;
      tick();
      if (phase == 'await_roll') {
        final String id = actor.send('roll', <String, Object?>{});
        final List<Map<String, Object?>> frames = await absorb(both);
        _failOnError(frames, id, 'roll by seat $seat at step $steps');
        continue;
      }
      final List<int> candidates = <int>[
        ...legal,
        for (int t = 0; t < 4; t++)
          if (!legal.contains(t)) t,
      ];
      bool moved = false;
      for (final int token in candidates) {
        tick();
        final String id = actor.send('move', <String, Object?>{'token': token});
        final List<Map<String, Object?>> frames = await absorb(both);
        final bool illegal = frames.any((Map<String, Object?> f) =>
            f['t'] == 'error' &&
            f['re'] == id &&
            _d(f)['code'] == 'ILLEGAL_MOVE');
        if (illegal) {
          continue;
        }
        _failOnError(
            frames, id, 'move of token $token by seat $seat at step $steps');
        moved = true;
        break;
      }
      if (!moved) {
        throw TestFailure('seat $seat had no legal token among 0..3 at step '
            '$steps (legal $legal)');
      }
      legal = <int>[];
    }
  }

  void _failOnError(List<Map<String, Object?>> frames, String id, String what) {
    for (final Map<String, Object?> f in frames) {
      if (f['t'] == 'error' && f['re'] == id) {
        throw TestFailure('$what was refused: ${f['d']}');
      }
    }
  }
}
