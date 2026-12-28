// Proof for docs/PROTOCOL.md sections 44.3.4, 44.5 and 44.6 (X91 leg B): the
// game socket attaches an account to a seat and records the result at
// `game_over`. Real WireServer, real sockets, a FakeClock that never moves
// unless a case moves it (support/x91_harness.dart). A win is forced the way
// c705_computer_seats_test.dart forces one: the engine state is rewritten so
// the seat on turn has three tokens home, the fourth one step out and a 1
// queued, and its `move` of token 3 ends the game. No assertion reads a die.
//
// Account keys are issued straight from the store (the route is proved in
// x91_account_routes_test.dart), so no case spends the HTTP POST window.
//
// Readings the section leaves open, taken the way that gives away least:
// - AMBIGUITY: 44.6 names `create`, `join` and `resume`. The key is taken on
//   `create_room`, `join_room` (a direct seat and a knock that is accepted
//   later), `resume`, and also on `play_computer` and `find_game`, the
//   section 34 and 33 ways to create and to join; without them a computer
//   game could not be recorded, which the brief for this leg expects.
// - AMBIGUITY: an `account_key` that is not a string, or names no account,
//   is ignored like an unknown key: the seat plays as a guest, no error.
// - AMBIGUITY: `resume` sets the seat's account from what it carries: a good
//   key attaches its account, no key or an unknown key leaves the seat a
//   guest from then on. A player who signs out mid-game is not recorded.
// - AMBIGUITY: "every signed-in seat that was in the game at game_over" is
//   read as a seat still playing: a seat that retired (left, kicked, away)
//   is not recorded and gets no friend ref, though it stays in the winner's
//   `opponents` list (it played).
// - AMBIGUITY: `game_over` carries the refs as `friend_refs: [ { "seat":
//   int, "ref": string } ]`, in seat order, only on the copy sent to a
//   recorded seat's socket and only when there is at least one; every other
//   copy of `game_over` is byte for byte what it was before leg B.
// - AMBIGUITY: `game_over` does not carry the points; the client reads
//   `history[0]` of `GET /account/profile` (44.6 says a store failure never
//   changes `game_over`, so nothing that depends on the store rides on it).

import 'dart:convert';
import 'dart:io';

import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/x91_harness.dart';

const String _file = 'test/x91_game_record_test.dart';

void _s(String name, Future<void> Function(X91Rig r) body,
        {bool signIn = true, String ruleset = '2026-10'}) =>
    x91Scenario(_file, name, body, signIn: signIn, ruleset: ruleset);

const Set<String> _gameOverKeys2610 = <String>{'winner', 'verify_url', 'seq'};

class _Seat {
  _Seat(this.c, this.seat, this.token, this.code);

  final C700Client c;
  final int seat;
  final String token;
  final String code;
}

String _key(X91Rig r, String sub, String name) {
  r.store!.upsert(sub, name);
  return r.store!.issueKey(sub);
}

Map<String, Object?> _doc(X91Rig r, String sub) => r.accountJson(sub);

Future<_Seat> _create(
  X91Rig r, {
  Object? key,
  bool sendKey = true,
  String name = 'Hana',
  int players = 2,
  bool? open,
}) async {
  final C700Client c = await r.open('host-$name');
  c.send('create_room', <String, Object?>{
    'name': name,
    'players': players,
    'install': r.freshInstall('host'),
    if (open != null) 'open': open,
    if (sendKey && key != null) 'account_key': key,
  });
  final Map<String, Object?> sa = await c.next();
  if (sa['t'] != 'seat_assigned') {
    throw TestFailure('create_room should seat; got ${fdesc(sa)}');
  }
  final Map<String, Object?> room = await c.untilType('room');
  return _Seat(c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String,
      fd(room)['code']! as String);
}

Future<_Seat> _join(X91Rig r, String code,
    {Object? key, String name = 'Gil'}) async {
  final C700Client c = await r.open('join-$name');
  c.send('join_room', <String, Object?>{
    'code': code,
    'name': name,
    'install': r.freshInstall('guest'),
    if (key != null) 'account_key': key,
  });
  final Map<String, Object?> sa = await c.next();
  if (sa['t'] != 'seat_assigned') {
    throw TestFailure('join_room should seat; got ${fdesc(sa)}');
  }
  await c.untilType('room');
  return _Seat(
      c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String, code);
}

Future<void> _start(_Seat host, List<_Seat> all) async {
  for (final _Seat s in all) {
    await s.c.sync();
  }
  host.c.send('start_game', <String, Object?>{});
  for (final _Seat s in all) {
    await s.c.untilType('game_started');
    await s.c.untilType('turn');
  }
  for (final _Seat s in all) {
    await s.c.sync();
  }
}

/// Puts [seat] one face from winning and on turn.
void _forceOneFromWin(X91Rig r, String code, int seat) {
  final Room room = r.registry.lookup(code)!;
  final Map<String, Object?> json = room.game!.toJson();
  json['currentSeat'] = seat;
  json['phase'] = 'awaitMove';
  json['queue'] = <int>[1];
  json['sixes'] = 0;
  if (json.containsKey('releaseOwed')) {
    json['releaseOwed'] = false;
  }
  final List<Object?> rows = json['tokens']! as List<Object?>;
  rows[seat] = <int>[57, 57, 57, 56];
  room.game = engine.GameState.fromJson(json);
  room.turnSegmentStartedAt = r.clock.now;
  // X324: the board above stands for a game that was played, so the roll
  // bookkeeping must say so too (rollSeats.length == rollCount).
  if (room.rollCount == 0) {
    room.rollSeats.add(seat);
    room.rollCount = 1;
  }
}

/// The winner moves; returns each socket's `game_over`, keyed by seat.
Future<Map<int, Map<String, Object?>>> _win(
    X91Rig r, _Seat winner, List<_Seat> all) async {
  _forceOneFromWin(r, winner.code, winner.seat);
  winner.c.send('move', <String, Object?>{'token': 3});
  return <int, Map<String, Object?>>{
    for (final _Seat s in all) s.seat: await s.c.untilType('game_over'),
  };
}

List<Map<String, Object?>> _refs(Map<String, Object?> gameOver) =>
    ((fd(gameOver)['friend_refs'] ?? <Object?>[]) as List<Object?>)
        .cast<Map<String, Object?>>();

void main() {
  group('44.6 two signed-in players', () {
    _s('GB-01 the winner and the loser each get one entry and their counters',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh, name: 'Hana');
      final _Seat g = await _join(r, h.code, key: kg, name: 'Gil');
      await _start(h, <_Seat>[h, g]);
      final int at = r.clock.now.millisecondsSinceEpoch;
      final Map<int, Map<String, Object?>> over =
          await _win(r, h, <_Seat>[h, g]);
      final String verifyUrl = fd(over[h.seat]!)['verify_url']! as String;
      expect(verifyUrl, isNotEmpty, reason: 'fixture: the record was saved');
      final Map<String, Object?> hd = _doc(r, 'sub-h');
      expect(<Object?>[
        hd['points'],
        hd['wins'],
        hd['losses'],
        hd['games']
      ], <Object?>[
        10,
        1,
        0,
        1
      ], reason: '44.5: a win over one human at level 1 is 10 points');
      expect(hd['history'], <Object?>[
        <String, Object?>{
          'at_ms': at,
          'seats': 2,
          'won': true,
          'place_points': 10,
          'verify_url': verifyUrl,
          'opponents': <Object?>[
            <String, Object?>{'name': 'Gil', 'friend': false},
          ],
        },
      ]);
      final Map<String, Object?> gd = _doc(r, 'sub-g');
      expect(<Object?>[
        gd['points'],
        gd['wins'],
        gd['losses'],
        gd['games']
      ], <Object?>[
        0,
        0,
        1,
        1
      ], reason: '44.5: a loss gives 0 and is still counted');
      expect(gd['history'], <Object?>[
        <String, Object?>{
          'at_ms': at,
          'seats': 2,
          'won': false,
          'place_points': 0,
          'verify_url': verifyUrl,
          'opponents': <Object?>[
            <String, Object?>{'name': 'Hana', 'friend': false},
          ],
        },
      ]);
    });

    _s('GB-02 game_over carries a friend ref for the other signed-in seat',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, key: kg);
      await _start(h, <_Seat>[h, g]);
      final Map<int, Map<String, Object?>> over =
          await _win(r, h, <_Seat>[h, g]);
      final List<Map<String, Object?>> hr = _refs(over[h.seat]!);
      final List<Map<String, Object?>> gr = _refs(over[g.seat]!);
      expect(hr, hasLength(1), reason: '44.3.4: one ref per other seat');
      expect(gr, hasLength(1));
      expect(hr.single.keys.toSet(), <String>{'seat', 'ref'});
      expect(hr.single['seat'], g.seat);
      expect(gr.single['seat'], h.seat);
      expect(hr.single['ref'], matches(friendRefShape));
      expect(hr.single['ref'], isNot(gr.single['ref']));
      expectCode(
          await r.addFriend(kh, <String, Object?>{'ref': gr.single['ref']}),
          404,
          'NO_SUCH_FRIEND',
          '44.3.4: a ref is only for the account of the socket it was sent '
              'to');
      final X91Res add =
          await r.addFriend(kh, <String, Object?>{'ref': hr.single['ref']});
      expect(add.status, 200, reason: 'the host adds the guest; got $add');
      expect((add.map['friend']! as Map<String, Object?>)['name'], 'Gil');
      expect((await r.friends(kg)).map['friends'], isEmpty,
          reason: '44.3.2: one way');
      final String text = jsonEncode(over.values.toList());
      for (final String secret in <String>[
        _doc(r, 'sub-g')['friend_code']! as String,
        _doc(r, 'sub-h')['friend_code']! as String,
        x91Hash('sub-g'),
        x91Hash('sub-h'),
        kh,
        kg,
      ]) {
        expect(text.contains(secret), isFalse,
            reason: '44.3.4: a ref never reveals the friend code or the hash');
      }
    });

    _s('GB-03 the friend flag reflects the recorder\'s own list',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      r.store!.addFriend(x91Hash('sub-h'), x91Hash('sub-g'));
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, key: kg);
      await _start(h, <_Seat>[h, g]);
      await _win(r, g, <_Seat>[h, g]);
      final Map<String, Object?> hEntry =
          (_doc(r, 'sub-h')['history']! as List<Object?>).single!
              as Map<String, Object?>;
      final Map<String, Object?> gEntry =
          (_doc(r, 'sub-g')['history']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(hEntry['opponents'], <Object?>[
        <String, Object?>{'name': 'Gil', 'friend': true},
      ]);
      expect(gEntry['opponents'], <Object?>[
        <String, Object?>{'name': 'Hana', 'friend': false},
      ]);
      expect(gEntry['won'], isTrue);
    });

    _s(
        'GB-04 the history and log lines hold no room code, no IP, no key, no '
        'hash', (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, key: kg);
      await _start(h, <_Seat>[h, g]);
      await _win(r, h, <_Seat>[h, g]);
      final String files = r.allFiles().values.join('\n');
      // Room codes are short and sequential (section 32 item 2), so look
      // for the code as a JSON string and for any code-like key.
      expect(files.contains('"${h.code}"') || files.contains('"code"'), isFalse,
          reason: '44.2: no room code in the account files');
      expect(files.contains(h.c.ip) || files.contains(g.c.ip), isFalse,
          reason: '44.2: no IP in the account files');
      final String log = r.printed.join('\n');
      for (final String secret in <String>[
        kh,
        kg,
        x91Hash('sub-h'),
        x91Hash('sub-g'),
        _doc(r, 'sub-h')['friend_code']! as String,
      ]) {
        expect(log.contains(secret), isFalse,
            reason: '44.4: no key, hash or code in a log line');
      }
      expect(log, contains('account_record'),
          reason: 'the recording logs its outcome');
    });
  });

  group('44.6 guests and stale keys', () {
    _s(
        'GB-05 a guest opponent: only the signed-in seat is recorded and no '
        'copy of game_over changes', (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, name: 'Gil');
      await _start(h, <_Seat>[h, g]);
      final Map<int, Map<String, Object?>> over =
          await _win(r, g, <_Seat>[h, g]);
      for (final Map<String, Object?> f in over.values) {
        expect(fd(f).keys.toSet(), _gameOverKeys2610,
            reason: 'no friend ref without another signed-in seat; got '
                '${fdesc(f)}');
      }
      final Map<String, Object?> hd = _doc(r, 'sub-h');
      expect(<Object?>[hd['points'], hd['wins'], hd['losses'], hd['games']],
          <Object?>[0, 0, 1, 1]);
      expect(
          r.allFiles().keys.where(
              (String p) => !p.contains('/keys/') && !p.contains('/codes/')),
          hasLength(1),
          reason: 'the guest has no account and none is made');
    });

    _s('GB-06 a guest winner over a signed-in loser: points by human count',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final _Seat h = await _create(r, name: 'Hana');
      final _Seat g = await _join(r, h.code, key: kh, name: 'Gil');
      await _start(h, <_Seat>[h, g]);
      await _win(r, g, <_Seat>[h, g]);
      final Map<String, Object?> hd = _doc(r, 'sub-h');
      expect(hd['points'], 10, reason: '44.5: a guest is a human opponent');
      expect(
          ((hd['history']! as List<Object?>).single!
              as Map<String, Object?>)['opponents'],
          <Object?>[
            <String, Object?>{'name': 'Hana', 'friend': false},
          ]);
    });

    _s(
        'GB-07 an unknown, malformed or non-string key plays as a guest with no '
        'error', (X91Rig r) async {
      for (final Object key in <Object>['A' * 43, 'nope', 42, true]) {
        final _Seat h = await _create(r, key: key);
        final _Seat g = await _join(r, h.code, key: key);
        expect(<int>[h.seat, g.seat], hasLength(2),
            reason: '44.6: a stale key never blocks play ($key)');
        await _start(h, <_Seat>[h, g]);
        await _win(r, h, <_Seat>[h, g]);
        h.c.send('leave_room', <String, Object?>{});
        g.c.send('leave_room', <String, Object?>{});
        await h.c.sync();
        await g.c.sync();
      }
      expect(r.allFiles(), isEmpty, reason: 'nothing recorded anywhere');
    });

    _s('GB-08 one account on two seats: the second plays as a guest',
        (X91Rig r) async {
      final String k1 = _key(r, 'sub-h', 'Hana');
      final String k2 = r.store!.issueKey('sub-h');
      final _Seat h = await _create(r, key: k1);
      final _Seat g = await _join(r, h.code, key: k2);
      await _start(h, <_Seat>[h, g]);
      final Map<int, Map<String, Object?>> over =
          await _win(r, g, <_Seat>[h, g]);
      final Map<String, Object?> hd = _doc(r, 'sub-h');
      expect(
          <Object?>[hd['games'], hd['wins'], hd['losses']], <Object?>[1, 0, 1],
          reason: '44.5: one account, one seat; the first seat keeps it');
      for (final Map<String, Object?> f in over.values) {
        expect(_refs(f), isEmpty, reason: 'no ref to oneself');
      }
    });

    _s('GB-09 sign-in off: a key is ignored and play is unchanged',
        (X91Rig r) async {
      final _Seat h = await _create(r, key: 'A' * 43);
      final _Seat g = await _join(r, h.code, key: 'B' * 43);
      await _start(h, <_Seat>[h, g]);
      final Map<int, Map<String, Object?>> over =
          await _win(r, h, <_Seat>[h, g]);
      expect(fd(over[h.seat]!).keys.toSet(), _gameOverKeys2610);
    }, signIn: false);
  });

  group('44.6 other ways to a seat', () {
    _s('GB-10 an approved knock carries its account to the seat',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh);
      h.c.send('set_guest_approval', <String, Object?>{'enabled': true});
      await h.c.sync();
      final C700Client c = await r.open('knocker');
      c.send('join_room', <String, Object?>{
        'code': h.code,
        'name': 'Gil',
        'install': r.freshInstall('k'),
        'account_key': kg,
      });
      expect((await c.next())['t'], 'knock_pending');
      final Map<String, Object?> knock = await h.c.untilType('knock');
      h.c.send('answer_knock', <String, Object?>{
        'knock_id': fd(knock)['knock_id'],
        'accept': true,
      });
      final Map<String, Object?> sa = await c.untilType('seat_assigned');
      await c.untilType('room');
      final _Seat g = _Seat(
          c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String, h.code);
      await _start(h, <_Seat>[h, g]);
      await _win(r, g, <_Seat>[h, g]);
      expect(_doc(r, 'sub-g')['wins'], 1);
      expect(_doc(r, 'sub-h')['losses'], 1);
    });

    _s('GB-11 resume: no key leaves the seat a guest, a key attaches it',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, key: kg);
      await _start(h, <_Seat>[h, g]);
      final C700Client h2 = await r.open('host-again');
      h2.send('resume', <String, Object?>{
        'code': h.code,
        'seat_token': h.token,
      });
      await h2.untilType('room');
      final C700Client g2 = await r.open('guest-again');
      g2.send('resume', <String, Object?>{
        'code': h.code,
        'seat_token': g.token,
        'account_key': kg,
      });
      await g2.untilType('room');
      await h2.sync();
      await g2.sync();
      final _Seat hh = _Seat(h2, h.seat, h.token, h.code);
      final _Seat gg = _Seat(g2, g.seat, g.token, g.code);
      await _win(r, gg, <_Seat>[hh, gg]);
      expect(_doc(r, 'sub-h')['games'], 0,
          reason: 'AMBIGUITY: a resume without a key leaves a guest');
      expect(_doc(r, 'sub-g')['games'], 1, reason: 'a resume with a key');
    });

    _s('GB-12 resume with a key attaches a seat that had none',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final _Seat h = await _create(r);
      final _Seat g = await _join(r, h.code);
      final C700Client h2 = await r.open('host-again');
      h2.send('resume', <String, Object?>{
        'code': h.code,
        'seat_token': h.token,
        'account_key': kh,
      });
      await h2.untilType('room');
      final _Seat hh = _Seat(h2, h.seat, h.token, h.code);
      await _start(hh, <_Seat>[hh, g]);
      await _win(r, hh, <_Seat>[hh, g]);
      expect(_doc(r, 'sub-h')['wins'], 1);
    });

    _s('GB-13 play_computer: recorded, no points, the computer named',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final C700Client c = await r.open('solo');
      c.send('play_computer', <String, Object?>{
        'name': 'Hana',
        'players': 2,
        'install': r.freshInstall('solo'),
        'account_key': kh,
      });
      final Map<String, Object?> sa = await c.untilType('seat_assigned');
      final Map<String, Object?> room = await c.untilType('room');
      await c.untilType('turn');
      await c.sync();
      final String code = fd(room)['code']! as String;
      final _Seat me = _Seat(
          c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String, code);
      final String botName = (r.registry
          .lookup(code)!
          .seats
          .firstWhere((Seat s) => s.bot != null)).name;
      final Map<int, Map<String, Object?>> over =
          await _win(r, me, <_Seat>[me]);
      expect(_refs(over[me.seat]!), isEmpty,
          reason: 'a computer seat has no account and gets no ref');
      final Map<String, Object?> hd = _doc(r, 'sub-h');
      expect(
          <Object?>[hd['points'], hd['wins'], hd['games']], <Object?>[0, 1, 1],
          reason: '44.5: no human opponent gives 0 points; wins still count');
      final Map<String, Object?> entry =
          (hd['history']! as List<Object?>).single! as Map<String, Object?>;
      expect(entry['place_points'], 0);
      expect(entry['opponents'], <Object?>[
        <String, Object?>{'name': botName, 'friend': false},
      ]);
    });

    _s('GB-14 find_game: a public seat carries its account', (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh, open: true);
      final C700Client c = await r.open('stranger');
      c.send('find_game', <String, Object?>{
        'name': 'Gil',
        'install': r.freshInstall('s'),
        'account_key': kg,
      });
      final Map<String, Object?> sa = await c.untilType('seat_assigned');
      await c.untilType('room');
      final _Seat g = _Seat(
          c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String, h.code);
      await _start(h, <_Seat>[h, g]);
      await _win(r, g, <_Seat>[h, g]);
      expect(_doc(r, 'sub-g')['points'], 10);
      expect(_doc(r, 'sub-h')['losses'], 1);
    });

    _s('GB-15 four seats, two humans and two computers: H counts humans only',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh, players: 4, open: true);
      final _Seat g = await _join(r, h.code, key: kg);
      await h.c.sync();
      r.clock.advance(const Duration(seconds: 60));
      h.c.send('fill_computer', <String, Object?>{});
      await h.c.untilType('game_started');
      await h.c.untilType('turn');
      await g.c.untilType('turn');
      await h.c.sync();
      await g.c.sync();
      final List<Seat> seats = r.registry.lookup(h.code)!.seats;
      await _win(r, h, <_Seat>[h, g]);
      final Map<String, Object?> entry =
          (_doc(r, 'sub-h')['history']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(entry['seats'], 4);
      expect(entry['place_points'], 10,
          reason: '44.5: H = 4 - 1 - 2 computer seats = 1');
      expect(
          entry['opponents'],
          <Object?>[
            for (final Seat s in seats)
              if (s.seat != h.seat)
                <String, Object?>{'name': s.name, 'friend': false},
          ],
          reason: '44.2: every other seat in seat order');
    });
  });

  group('44.6 retirement, failure and repeat games', () {
    _s('GB-16 a retired seat is not recorded but stays an opponent',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final String kk = _key(r, 'sub-k', 'Kai');
      final _Seat h = await _create(r, key: kh, players: 3);
      final _Seat g = await _join(r, h.code, key: kg, name: 'Gil');
      final _Seat k = await _join(r, h.code, key: kk, name: 'Kai');
      await _start(h, <_Seat>[h, g, k]);
      h.c.send('kick', <String, Object?>{'seat': k.seat});
      await h.c.untilType('seat_retired');
      await g.c.untilType('seat_retired');
      await h.c.sync();
      await g.c.sync();
      final Map<int, Map<String, Object?>> over =
          await _win(r, h, <_Seat>[h, g]);
      expect(_doc(r, 'sub-k')['games'], 0,
          reason: 'AMBIGUITY: a retired seat is not recorded');
      expect(_refs(over[h.seat]!).map((Map<String, Object?> m) => m['seat']),
          <Object?>[g.seat],
          reason: 'no ref for a retired seat');
      final Map<String, Object?> entry =
          (_doc(r, 'sub-h')['history']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(
          (entry['opponents']! as List<Object?>)
              .map((Object? o) => (o! as Map<String, Object?>)['name']),
          containsAll(<String>['Gil', 'Kai']));
      expect(entry['place_points'], 20, reason: 'H = 2 humans');
    }, ruleset: '2026-11');

    _s('GB-17 a store failure is logged and game_over is unchanged',
        (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, key: kg);
      await _start(h, <_Seat>[h, g]);
      await Process.run('chmod', <String>['500', r.dir.path]);
      final Map<int, Map<String, Object?>> over;
      try {
        over = await _win(r, h, <_Seat>[h, g]);
      } finally {
        await Process.run('chmod', <String>['700', r.dir.path]);
      }
      expect(fd(over[h.seat]!)['verify_url'], isNotEmpty);
      expect(_refs(over[h.seat]!), hasLength(1),
          reason: 'the refs do not depend on the store');
      expect(_doc(r, 'sub-h')['games'], 0, reason: 'the write failed');
      final String log = r.printed.join('\n');
      expect(log, contains('account_record outcome=store_failed'));
      expect(log.contains(x91Hash('sub-h')), isFalse);
    });

    _s(
        'GB-18 a rematch keeps each seat\'s account and adds a second entry '
        'newest first', (X91Rig r) async {
      final String kh = _key(r, 'sub-h', 'Hana');
      final String kg = _key(r, 'sub-g', 'Gil');
      final _Seat h = await _create(r, key: kh);
      final _Seat g = await _join(r, h.code, key: kg);
      await _start(h, <_Seat>[h, g]);
      await _win(r, h, <_Seat>[h, g]);
      await h.c.sync();
      await g.c.sync();
      r.clock.advance(const Duration(seconds: 5));
      h.c.send('rematch', <String, Object?>{});
      await h.c.sync();
      g.c.send('rematch', <String, Object?>{});
      await g.c.untilType('turn');
      await h.c.untilType('turn');
      await h.c.sync();
      await g.c.sync();
      final Seat newG = r.registry
          .lookup(h.code)!
          .seats
          .firstWhere((Seat s) => s.seatToken == g.token);
      final _Seat g2 = _Seat(g.c, newG.seat, g.token, g.code);
      final Seat newH = r.registry
          .lookup(h.code)!
          .seats
          .firstWhere((Seat s) => s.seatToken == h.token);
      final _Seat h2 = _Seat(h.c, newH.seat, h.token, h.code);
      await _win(r, g2, <_Seat>[h2, g2]);
      final List<Object?> history =
          _doc(r, 'sub-g')['history']! as List<Object?>;
      expect(history, hasLength(2));
      expect((history[0]! as Map<String, Object?>)['won'], isTrue,
          reason: '44.2: newest first');
      expect((history[1]! as Map<String, Object?>)['won'], isFalse);
      expect(_doc(r, 'sub-h')['games'], 2);
    });
  });
}
