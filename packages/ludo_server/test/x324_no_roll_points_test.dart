// Order 798 (X324): a game in which no die was ever rolled gives no points to
// any signed-in seat. Wins, losses, games, week_games, history and opponents
// are recorded as before, and with one roll or more the section 44.5 score is
// unchanged. A rematch counts its own rolls only. Real WireServer and real
// sockets (support/x91_harness.dart). The 2026-11 ruleset is used because
// there a player who leaves is retired, which ends a two-player game.

import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/x91_harness.dart';

const String _file = 'test/x324_no_roll_points_test.dart';

void _s(String name, Future<void> Function(X91Rig r) body) =>
    x91Scenario(_file, name, body, ruleset: '2026-11');

class _Seat {
  _Seat(this.c, this.seat, this.token, this.code);

  final C700Client c;
  final int seat;
  final String token;
  final String code;
}

class _Table {
  _Table(this.host, this.guest, this.onTurn);

  final _Seat host;
  final _Seat guest;

  /// The seat the first `turn` of the game named.
  final int onTurn;

  _Seat get mover => onTurn == host.seat ? host : guest;
  _Seat get waiter => onTurn == host.seat ? guest : host;
}

String _key(X91Rig r, String sub, String name) {
  r.store!.upsert(sub, name);
  return r.store!.issueKey(sub);
}

Future<_Seat> _seated(C700Client c, String? code) async {
  final Map<String, Object?> sa = await c.next();
  if (sa['t'] != 'seat_assigned') {
    throw TestFailure('fixture: expected seat_assigned; got ${fdesc(sa)}');
  }
  final Map<String, Object?> room = await c.untilType('room');
  return _Seat(c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String,
      code ?? fd(room)['code']! as String);
}

/// Two signed-in humans in a started two-player game, no die rolled yet.
Future<_Table> _table(X91Rig r) async {
  final String kh = _key(r, 'sub-h', 'Hana');
  final String kg = _key(r, 'sub-g', 'Gil');
  final C700Client hc = await r.open('host');
  hc.send('create_room', <String, Object?>{
    'name': 'Hana',
    'players': 2,
    'install': r.freshInstall('host'),
    'account_key': kh,
  });
  final _Seat host = await _seated(hc, null);
  final C700Client gc = await r.open('guest');
  gc.send('join_room', <String, Object?>{
    'code': host.code,
    'name': 'Gil',
    'install': r.freshInstall('guest'),
    'account_key': kg,
  });
  final _Seat guest = await _seated(gc, host.code);
  await hc.sync();
  await gc.sync();
  hc.send('start_game', <String, Object?>{});
  await hc.untilType('game_started');
  await gc.untilType('game_started');
  final Map<String, Object?> turn = await hc.untilType('turn');
  await gc.untilType('turn');
  await hc.sync();
  await gc.sync();
  return _Table(host, guest, fd(turn)['seat']! as int);
}

/// One real `roll` by the seat on turn, over its socket.
Future<void> _realRoll(X91Rig r, _Table t) async {
  t.mover.c.send('roll', <String, Object?>{});
  await t.host.c.untilType('rolled');
  await t.guest.c.untilType('rolled');
  await t.host.c.sync();
  await t.guest.c.sync();
  _expectRolls(r, t.host.code, 1, 'fixture: one accepted roll');
}

void _expectRolls(X91Rig r, String code, int want, String because) {
  final int got = r.registry.lookup(code)!.rollCount;
  expect(got, want, reason: '$because: expected rollCount $want, got $got');
}

/// [leaver] leaves the table; [stayer] gets `game_over` as the winner.
Future<void> _leave(_Seat leaver, _Seat stayer) async {
  leaver.c.send('leave_room', <String, Object?>{});
  final Map<String, Object?> over = await stayer.c.untilType('game_over');
  expect(fd(over)['winner'], stayer.seat,
      reason: 'fixture: the seat that stayed wins when the other leaves; '
          'expected winner ${stayer.seat}, got ${fdesc(over)}');
  await stayer.c.sync();
}

/// [winner] moves its last token home from a rewritten board. The roll
/// bookkeeping is left exactly as it is.
Future<void> _forcedWin(X91Rig r, _Seat winner, List<_Seat> all) async {
  final Room room = r.registry.lookup(winner.code)!;
  final Map<String, Object?> json = room.game!.toJson();
  json['currentSeat'] = winner.seat;
  json['phase'] = 'awaitMove';
  json['queue'] = <int>[1];
  json['sixes'] = 0;
  if (json.containsKey('releaseOwed')) {
    json['releaseOwed'] = false;
  }
  (json['tokens']! as List<Object?>)[winner.seat] = <int>[57, 57, 57, 56];
  room.game = engine.GameState.fromJson(json);
  room.turnSegmentStartedAt = r.clock.now;
  winner.c.send('move', <String, Object?>{'token': 3});
  for (final _Seat s in all) {
    await s.c.untilType('game_over');
  }
  for (final _Seat s in all) {
    await s.c.sync();
  }
}

/// The account of [sub] after [games] games, all won, with [points] in total
/// and [lastGame] points for the newest one.
void _expectWinner(
  X91Rig r,
  String sub, {
  required int points,
  required int games,
  required int lastGame,
  required String opponent,
  required String because,
}) {
  final Map<String, Object?> doc = r.accountJson(sub);
  final List<Object?> history = doc['history']! as List<Object?>;
  expect(history, hasLength(games),
      reason: '$because: expected $games history entries, got $history');
  final Map<String, Object?> newest = history.first! as Map<String, Object?>;
  final Map<String, Object?> got = <String, Object?>{
    'points': doc['points'],
    // Section 51.6: a zero week field is left out of the file.
    'week_points': doc['week_points'] ?? 0,
    'history[0].place_points': newest['place_points'],
    'history[0].won': newest['won'],
    'history[0].opponents': newest['opponents'],
    'wins': doc['wins'],
    'losses': doc['losses'],
    'games': doc['games'],
    'week_games': doc['week_games'],
  };
  final Map<String, Object?> want = <String, Object?>{
    'points': points,
    'week_points': points,
    'history[0].place_points': lastGame,
    'history[0].won': true,
    'history[0].opponents': <Object?>[
      <String, Object?>{'name': opponent, 'friend': false},
    ],
    'wins': games,
    'losses': 0,
    'games': games,
    'week_games': games,
  };
  expect(got, want, reason: '$because: expected $want, got $got');
}

void main() {
  group('X324 a game with no roll gives no points', () {
    _s('NR-01 the other seat leaves before any roll: a win worth 0',
        (X91Rig r) async {
      final _Table t = await _table(r);
      _expectRolls(r, t.host.code, 0, 'fixture: nothing rolled yet');
      await _leave(t.guest, t.host);
      _expectWinner(r, 'sub-h',
          points: 0,
          games: 1,
          lastGame: 0,
          opponent: 'Gil',
          because: 'X324: no die was rolled, so the win scores 0');
    });

    _s('NR-02 the other seat leaves after one real roll: 10 points',
        (X91Rig r) async {
      final _Table t = await _table(r);
      await _realRoll(r, t);
      await _leave(t.guest, t.host);
      _expectWinner(r, 'sub-h',
          points: 10,
          games: 1,
          lastGame: 10,
          opponent: 'Gil',
          because: '44.5: one roll makes a played game, scored as before');
    });

    _s('NR-03 a forced win with rollCount 0: 0 points for every seat',
        (X91Rig r) async {
      final _Table t = await _table(r);
      _expectRolls(r, t.host.code, 0, 'fixture: nothing rolled yet');
      await _forcedWin(r, t.host, <_Seat>[t.host, t.guest]);
      _expectWinner(r, 'sub-h',
          points: 0,
          games: 1,
          lastGame: 0,
          opponent: 'Gil',
          because: 'X324: rollCount 0 at game_over scores 0');
      final Map<String, Object?> loser = r.accountJson('sub-g');
      final List<Object?> got = <Object?>[
        loser['points'],
        loser['wins'],
        loser['losses'],
        loser['games'],
        loser['week_games'],
      ];
      expect(got, <Object?>[0, 0, 1, 1, 1],
          reason: 'X324: the loser is recorded as before; expected '
              '[points, wins, losses, games, week_games] = [0, 0, 1, 1, 1], '
              'got $got');
    });

    _s('NR-04 a rematch with no roll adds nothing to the played game',
        (X91Rig r) async {
      final _Table t = await _table(r);
      await _realRoll(r, t);
      await _forcedWin(r, t.host, <_Seat>[t.host, t.guest]);
      _expectWinner(r, 'sub-h',
          points: 10,
          games: 1,
          lastGame: 10,
          opponent: 'Gil',
          because: 'fixture: the first, played game scores 10');
      r.clock.advance(const Duration(seconds: 5));
      t.host.c.send('rematch', <String, Object?>{});
      await t.host.c.sync();
      t.guest.c.send('rematch', <String, Object?>{});
      await t.host.c.untilType('turn');
      await t.guest.c.untilType('turn');
      await t.host.c.sync();
      await t.guest.c.sync();
      _Seat now(_Seat old) => _Seat(
          old.c,
          r.registry
              .lookup(old.code)!
              .seats
              .firstWhere((Seat s) => s.seatToken == old.token)
              .seat,
          old.token,
          old.code);
      final _Seat host = now(t.host);
      final _Seat guest = now(t.guest);
      _expectRolls(r, host.code, 0, 'X324: a rematch counts its own rolls');
      await _leave(guest, host);
      _expectWinner(r, 'sub-h',
          points: 10,
          games: 2,
          lastGame: 0,
          opponent: 'Gil',
          because: 'X324: the unplayed rematch leaves the total at the first '
              'game');
    });

    _s('NR-05 a refused out-of-turn roll is not a roll: 0 points',
        (X91Rig r) async {
      final _Table t = await _table(r);
      t.waiter.c.send('roll', <String, Object?>{});
      final Map<String, Object?> answer = await t.waiter.c.next();
      expect(answer['t'], 'error',
          reason: 'fixture: a roll out of turn is refused; expected error, '
              'got ${fdesc(answer)}');
      _expectRolls(r, t.host.code, 0, 'a refused roll does not count');
      await _leave(t.waiter, t.mover);
      final bool hostWon = t.mover.seat == t.host.seat;
      _expectWinner(r, hostWon ? 'sub-h' : 'sub-g',
          points: 0,
          games: 1,
          lastGame: 0,
          opponent: hostWon ? 'Gil' : 'Hana',
          because: 'X324: only an accepted roll makes a played game');
    });
  });
}
