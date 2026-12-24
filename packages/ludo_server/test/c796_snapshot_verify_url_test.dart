// Work order 796: a player who comes back into a finished game gets the same
// check link as the players who stayed (docs/PROTOCOL.md section 11.2: "The
// reconnect snapshot carries the same value").
//
//   FINISHED: the `room` snapshot carries `verify_url`, the exact string
//   `game_over` carried, and "" when the record could not be stored.
//   LOBBY and PLAYING, the rematch lobby and the rematch game included: the
//   key is absent.
//
// Every assertion is on frames read from real WebSockets against a real
// WireServer. The fixture injects the verify store, and rewrites the engine
// state between frames so that one `move` (or one turn timer step) wins: no
// die is rolled, so no result depends on a face. The registry's draws come
// from Random(796) and the clock is fake. A failure names its scenario;
// rerun it with:
//   cd packages/ludo_server && \
//   dart test test/c796_snapshot_verify_url_test.dart -N '<test name>'

import 'dart:io';
import 'dart:math';

import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/test_install.dart';
import 'support/wire_harness.dart';

const String _urlBase = 'https://verify.example.test/v/';
const int _seed = 796;
const int _turnSeconds = 45;

typedef Json = Map<String, Object?>;

Json _d(Json frame) => frame['d']! as Json;

/// What one call of `save` does.
enum _Save { keeps, refuses, throwsStateError, throwsString }

/// A verify store that follows [plan], one entry per call, and then repeats
/// the last entry.
class _PlannedStore implements VerifyStore {
  _PlannedStore(this.plan);

  final List<_Save> plan;
  int calls = 0;
  final Map<String, String> records = <String, String>{};

  @override
  bool save(String gameId, String json) {
    final _Save what = plan[min(calls, plan.length - 1)];
    calls++;
    switch (what) {
      case _Save.keeps:
        records[gameId] = json;
        return true;
      case _Save.refuses:
        return false;
      case _Save.throwsStateError:
        throw StateError('simulated disk failure');
      case _Save.throwsString:
        // Anything can be thrown in Dart.
        // ignore: only_throw_errors
        throw 'disk full';
    }
  }

  @override
  String? load(String gameId) => records[gameId];

  @override
  int purgeOlderThan(DateTime cutoff) => 0;
}

class _Rig {
  _Rig._(this.scenario, this.ruleset, this.store, this.registry, this.server,
      this.clock);

  final String scenario;
  final String ruleset;
  final _PlannedStore store;
  final RoomRegistry registry;
  final WireServer server;
  final FakeClock clock;
  final List<WireTestClient> clients = <WireTestClient>[];

  late final String code;

  /// Seat number to the socket and token that hold it now.
  final Map<int, WireTestSeat> seats = <int, WireTestSeat>{};

  late int hostSeat;

  static Future<_Rig> start(
    String scenario, {
    List<_Save> plan = const <_Save>[_Save.keeps],
    String ruleset = '2026-10',
  }) async {
    final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 24));
    final _PlannedStore store = _PlannedStore(plan);
    final RoomRegistry registry = RoomRegistry(
      clock: clock,
      secure: Random(_seed),
      linkRandom: Random(_seed + 1),
      verifyStore: store,
      verifyUrlBase: _urlBase,
      ruleset: ruleset,
    );
    // The limiter's clock never moves, so a jump of the game clock cannot
    // change what it allows.
    final WireServer server = WireServer(
      registry: registry,
      rateLimiter: RateLimiter(clock: FakeClock(clock.now)),
      clock: clock,
      automaticTurnExpiry: false,
    );
    await server.start(address: InternetAddress.loopbackIPv4, port: 0);
    final _Rig rig = _Rig._(scenario, ruleset, store, registry, server, clock);
    addTearDown(() async {
      for (final WireTestClient c in rig.clients) {
        await c.close();
      }
      await server.close();
    });
    return rig;
  }

  String ctx(String step) => 'scenario "$scenario", step "$step", '
      'RULESET=$ruleset, Random($_seed), store plan '
      '${<String>[for (final _Save s in store.plan) s.name]}; rerun: dart '
      'test test/c796_snapshot_verify_url_test.dart -N "$scenario"';

  Uri get _uri =>
      Uri(scheme: 'ws', host: '127.0.0.1', port: server.port, path: '/');

  Future<WireTestClient> open() async {
    final WireTestClient client = await WireTestClient.connect(_uri);
    clients.add(client);
    return client;
  }

  Future<Json> read(WireTestClient client, String type, String step) async {
    try {
      return await receiveType(client, type,
          maxFrames: 16, perFrame: const Duration(seconds: 3));
    } on TestFailure catch (e) {
      throw TestFailure('expected a "$type" frame, got: ${e.message} '
          '[${ctx(step)}]');
    } on StateError catch (e) {
      throw TestFailure('expected a "$type" frame, got a closed socket: '
          '${e.message} [${ctx(step)}]');
    }
  }

  /// Creates a room of [players] seats and fills it over the wire.
  Future<void> seat(int players) async {
    final WireTestLobby lobby = await buildWireTestLobby(
      _uri,
      clients,
      players: players,
      rules: const <String, Object?>{'turn_seconds': _turnSeconds},
    );
    code = lobby.code;
    hostSeat = lobby.host.seat;
    seats[lobby.host.seat] = lobby.host;
    seats[lobby.guest.seat] = lobby.guest;
    for (int i = 2; i < players; i++) {
      final WireTestClient c = await open();
      c.send('join_room', <String, Object?>{
        'install': freshTestInstall(),
        'code': code,
        'name': 'Guest $i',
      });
      final Json assigned = _d(await read(c, 'seat_assigned', 'join'));
      await read(c, 'room', 'join');
      final int number = assigned['seat']! as int;
      seats[number] = WireTestSeat(
          client: c, seat: number, token: assigned['seat_token']! as String);
      for (final WireTestSeat s in seats.values) {
        if (s.seat != number) {
          await read(s.client, 'player_joined', 'join');
        }
      }
    }
  }

  List<int> get numbers => seats.keys.toList()..sort();

  int get otherSeat => numbers.firstWhere((int n) => n != hostSeat);

  /// The host starts; every socket is read up to the opening turn. Returns
  /// the game id.
  Future<String> startGame() async {
    seats[hostSeat]!.client.send('start_game', <String, Object?>{});
    return readStart('start');
  }

  Future<String> readStart(String step) async {
    String? gameId;
    for (final int n in numbers) {
      final Json started =
          _d(await read(seats[n]!.client, 'game_started', step));
      await read(seats[n]!.client, 'turn', step);
      gameId = started['game_id']! as String;
    }
    return gameId!;
  }

  /// Puts [winner] on turn, three tokens home and the fourth 3 short, with a
  /// 3 waiting to be spent: the only legal move wins that seat its place.
  void arm(int winner) {
    final Room room = registry.lookup(code)!;
    final Json json = room.game!.toJson();
    json['currentSeat'] = winner;
    json['phase'] = 'awaitMove';
    json['queue'] = <int>[3];
    json['sixes'] = 0;
    if (json.containsKey('releaseOwed')) {
      json['releaseOwed'] = false;
    }
    (json['tokens']! as List<Object?>)[winner] = <int>[57, 57, 57, 54];
    room.game = engine.GameState.fromJson(json);
    room.turnSegmentStartedAt = clock.now;
  }

  /// Reads `game_over` on every socket of [who] and returns the one
  /// `verify_url` they all carried.
  Future<String> gameOver(Iterable<int> who, String step) async {
    final Set<Object?> urls = <Object?>{};
    for (final int n in who) {
      final Json over = _d(await read(seats[n]!.client, 'game_over', step));
      expect(over.containsKey('verify_url'), isTrue,
          reason: 'expected game_over to carry verify_url, got $over on seat '
              '$n [${ctx(step)}]');
      urls.add(over['verify_url']);
    }
    expect(urls, hasLength(1),
        reason: 'expected one verify_url on every socket, got $urls '
            '[${ctx(step)}]');
    expect(registry.lookup(code)!.state, RoomState.finished,
        reason: 'expected the room FINISHED after game_over, got '
            '${registry.lookup(code)!.state} [${ctx(step)}]');
    return urls.single! as String;
  }

  /// [winner] makes the winning move over its own socket.
  Future<String> winByMove(int winner, {String step = 'winning move'}) async {
    arm(winner);
    seats[winner]!.client.send('move', <String, Object?>{'token': 3});
    return gameOver(numbers, step);
  }

  /// The turn timer makes the winning move.
  Future<String> winByTimer(int winner) async {
    arm(winner);
    clock.advance(const Duration(seconds: _turnSeconds + 1));
    server.runTurnExpiryOnce();
    return gameOver(numbers, 'winning timer step');
  }

  /// The player behind [number] comes back on a new socket. Returns the
  /// `room` snapshot and keeps the new socket as that seat's.
  Future<Json> resume(int number, String step) async {
    final WireTestSeat old = seats[number]!;
    final WireTestClient fresh = await open();
    fresh.send('resume', <String, Object?>{
      'code': code,
      'seat_token': old.token,
    });
    await read(fresh, 'seat_assigned', step);
    final Json room = _d(await read(fresh, 'room', step));
    seats[number] = WireTestSeat(client: fresh, seat: number, token: old.token);
    return room;
  }

  /// Closes the sockets of [who] together and waits until the server has
  /// seen every one of them go.
  Future<void> drop(List<int> who, String step) async {
    await Future.wait(<Future<void>>[
      for (final int n in who) seats[n]!.client.close(),
    ]);
    final Stopwatch bound = Stopwatch()..start();
    bool gone() => registry
        .lookup(code)!
        .seats
        .where((s) => who.contains(s.seat))
        .every((s) => !s.connected);
    while (!gone()) {
      if (bound.elapsed > const Duration(seconds: 5)) {
        fail('expected seats $who marked disconnected, still connected after '
            '5 s [${ctx(step)}]');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  void expectLink(Json room, String wanted, String step) {
    expect(room['state'], 'FINISHED',
        reason: 'expected a FINISHED snapshot, got state ${room['state']} '
            '[${ctx(step)}]');
    expect(room.containsKey('verify_url'), isTrue,
        reason: 'expected the FINISHED snapshot to carry verify_url "$wanted" '
            '(what game_over carried), got no such key; keys '
            '${room.keys.toList()} [${ctx(step)}]');
    expect(room['verify_url'], wanted,
        reason: 'expected snapshot verify_url "$wanted" (what game_over '
            'carried), got "${room['verify_url']}" [${ctx(step)}]');
  }

  void expectNoLink(Json room, String state, String step) {
    expect(room['state'], state,
        reason: 'expected a $state snapshot, got state ${room['state']} '
            '[${ctx(step)}]');
    expect(room.containsKey('verify_url'), isFalse,
        reason: 'expected no verify_url key in a $state snapshot, got '
            '"${room['verify_url']}" [${ctx(step)}]');
  }

  /// The url of a game whose record was stored, checked against the store.
  void expectStored(String url, String gameId, String step) {
    expect(url, '$_urlBase$gameId',
        reason: 'expected game_over.verify_url $_urlBase$gameId, got "$url" '
            '[${ctx(step)}]');
    expect(store.load(gameId), isNotNull,
        reason: 'expected a stored record for $gameId, got none '
            '[${ctx(step)}]');
  }
}

/// A scenario on a fresh server; its name is the test name.
void _scenario(
  String name,
  Future<void> Function(_Rig rig) body, {
  List<_Save> plan = const <_Save>[_Save.keeps],
  String ruleset = '2026-10',
}) {
  test(name, () async {
    await body(await _Rig.start(name, plan: plan, ruleset: ruleset));
  });
}

/// The three ways a playing seat is retired (sections 28 and 33). Each
/// retires [_Rig.otherSeat] of a two-seat game, which ends it.
final Map<String, Future<void> Function(_Rig)> _retirements =
    <String, Future<void> Function(_Rig)>{
  'leave_room': (_Rig rig) async {
    rig.seats[rig.otherSeat]!.client.send('leave_room', <String, Object?>{});
  },
  'host kick': (_Rig rig) async {
    rig.seats[rig.hostSeat]!.client
        .send('kick', <String, Object?>{'seat': rig.otherSeat});
  },
  '120 s absence': (_Rig rig) async {
    await rig.drop(<int>[rig.otherSeat], 'absent seat drops');
    await rig.read(
        rig.seats[rig.hostSeat]!.client, 'presence', 'absent seat drops');
    rig.clock.advance(const Duration(seconds: 121));
    rig.server.runTurnExpiryOnce();
  },
};

void main() {
  group('case 1: won by a move', () {
    _scenario('1a both seats that stayed resume and get the link', (rig) async {
      await rig.seat(2);
      final String gameId = await rig.startGame();
      final String url = await rig.winByMove(rig.hostSeat);
      rig.expectStored(url, gameId, 'winning move');
      for (final int n in rig.numbers) {
        rig.expectLink(
            await rig.resume(n, 'resume seat $n'), url, 'resume seat $n');
      }
    });

    _scenario('1b both sockets drop together, then both come back',
        (rig) async {
      await rig.seat(2);
      final String gameId = await rig.startGame();
      final String url = await rig.winByMove(rig.otherSeat);
      rig.expectStored(url, gameId, 'winning move');
      await rig.drop(rig.numbers, 'both drop');
      for (final int n in rig.numbers) {
        rig.expectLink(
            await rig.resume(n, 'resume seat $n'), url, 'resume seat $n');
      }
    });

    _scenario('1c a replayed winning move and a repeated resume keep the link',
        (rig) async {
      await rig.seat(2);
      final String gameId = await rig.startGame();
      final String url = await rig.winByMove(rig.hostSeat);
      rig.expectStored(url, gameId, 'winning move');
      final WireTestClient c = rig.seats[rig.hostSeat]!.client;
      c.send('move', <String, Object?>{'token': 3});
      await rig.read(c, 'error', 'replayed winning move');
      for (int i = 1; i <= 3; i++) {
        rig.expectLink(await rig.resume(rig.hostSeat, 'resume number $i'), url,
            'resume number $i');
      }
      expect(rig.store.calls, 1,
          reason: 'expected one save, got ${rig.store.calls} '
              '[${rig.ctx('after replays')}]');
    });

    _scenario('1d the other seat leaves the finished room, then a resume',
        (rig) async {
      await rig.seat(2);
      final String gameId = await rig.startGame();
      final String url = await rig.winByMove(rig.hostSeat);
      rig.expectStored(url, gameId, 'winning move');
      rig.seats[rig.otherSeat]!.client.send('leave_room', <String, Object?>{});
      await rig.read(rig.seats[rig.hostSeat]!.client, 'player_left',
          'leave after the end');
      rig.expectLink(await rig.resume(rig.hostSeat, 'resume after leave'), url,
          'resume after leave');
    });

    _scenario('1e the winning move is made by the turn timer', (rig) async {
      await rig.seat(2);
      final String gameId = await rig.startGame();
      final String url = await rig.winByTimer(rig.otherSeat);
      rig.expectStored(url, gameId, 'winning timer step');
      for (final int n in rig.numbers) {
        rig.expectLink(
            await rig.resume(n, 'resume seat $n'), url, 'resume seat $n');
      }
    });
  });

  group('case 2: ended by a retirement that leaves one playing seat', () {
    _retirements.forEach((String how, Future<void> Function(_Rig) retire) {
      _scenario('2 $how: the seat that is left resumes and gets the link',
          (rig) async {
        await rig.seat(2);
        final String gameId = await rig.startGame();
        await retire(rig);
        final String url =
            await rig.gameOver(<int>[rig.hostSeat], 'retirement by $how');
        rig.expectStored(url, gameId, 'retirement by $how');
        rig.expectLink(
            await rig.resume(rig.hostSeat, 'resume'), url, 'resume after $how');
      }, ruleset: '2026-11');
    });

    _scenario(
        '2 three seats: two leave in turn, the last one resumes and gets the '
        'link', (rig) async {
      await rig.seat(3);
      final String gameId = await rig.startGame();
      final List<int> leavers =
          rig.numbers.where((int n) => n != rig.hostSeat).toList();
      rig.seats[leavers[0]]!.client.send('leave_room', <String, Object?>{});
      await rig.read(
          rig.seats[rig.hostSeat]!.client, 'seat_retired', 'first leave');
      rig.expectNoLink(await rig.resume(rig.hostSeat, 'after first leave'),
          'PLAYING', 'after first leave');
      rig.seats[leavers[1]]!.client.send('leave_room', <String, Object?>{});
      final String url =
          await rig.gameOver(<int>[rig.hostSeat], 'second leave');
      rig.expectStored(url, gameId, 'second leave');
      rig.expectLink(await rig.resume(rig.hostSeat, 'resume'), url,
          'resume after second leave');
    }, ruleset: '2026-11');
  });

  group('case 3: the record could not be saved', () {
    for (final _Save how in <_Save>[
      _Save.refuses,
      _Save.throwsStateError,
      _Save.throwsString,
    ]) {
      _scenario(
          '3 won by a move, store ${how.name}: game_over and the snapshot '
          'carry an empty url', (rig) async {
        await rig.seat(2);
        await rig.startGame();
        final String url = await rig.winByMove(rig.hostSeat);
        expect(url, '',
            reason: 'expected game_over.verify_url "", got "$url" '
                '[${rig.ctx('winning move')}]');
        for (final int n in rig.numbers) {
          rig.expectLink(
              await rig.resume(n, 'resume seat $n'), '', 'resume seat $n');
        }
        expect(rig.store.calls, 1,
            reason: 'expected a resume not to save again: 1 call, got '
                '${rig.store.calls} [${rig.ctx('after resumes')}]');
      }, plan: <_Save>[how]);

      _scenario(
          '3 ended by leave_room, store ${how.name}: game_over and the '
          'snapshot carry an empty url', (rig) async {
        await rig.seat(2);
        await rig.startGame();
        await _retirements['leave_room']!(rig);
        final String url =
            await rig.gameOver(<int>[rig.hostSeat], 'leave_room');
        expect(url, '',
            reason: 'expected game_over.verify_url "", got "$url" '
                '[${rig.ctx('leave_room')}]');
        rig.expectLink(
            await rig.resume(rig.hostSeat, 'resume'), '', 'resume after end');
      }, plan: <_Save>[how], ruleset: '2026-11');
    }
  });

  group('case 4: LOBBY and PLAYING have no verify_url key', () {
    for (final String ruleset in <String>['2026-10', '2026-11']) {
      _scenario('4 $ruleset: every LOBBY and PLAYING snapshot', (rig) async {
        // The frames that answer create_room and join_room.
        final WireTestClient a = await rig.open();
        a.send('create_room', <String, Object?>{'name': 'Host', 'players': 2});
        final Json sa = _d(await rig.read(a, 'seat_assigned', 'create'));
        final Json created = _d(await rig.read(a, 'room', 'create'));
        rig.expectNoLink(created, 'LOBBY', 'create_room answer');
        rig.code = created['code']! as String;
        rig.hostSeat = sa['seat']! as int;
        rig.seats[rig.hostSeat] = WireTestSeat(
            client: a, seat: rig.hostSeat, token: sa['seat_token']! as String);
        final WireTestClient b = await rig.open();
        b.send('join_room', <String, Object?>{
          'install': freshTestInstall(),
          'code': rig.code,
          'name': 'Guest',
        });
        final Json sb = _d(await rig.read(b, 'seat_assigned', 'join'));
        rig.expectNoLink(
            _d(await rig.read(b, 'room', 'join')), 'LOBBY', 'join_room answer');
        final int guest = sb['seat']! as int;
        rig.seats[guest] = WireTestSeat(
            client: b, seat: guest, token: sb['seat_token']! as String);

        rig.expectNoLink(await rig.resume(rig.hostSeat, 'lobby resume'),
            'LOBBY', 'lobby resume');
        await rig.startGame();
        rig.expectNoLink(await rig.resume(guest, 'playing resume'), 'PLAYING',
            'resume in PLAYING before any move');
        rig.arm(rig.hostSeat);
        rig.expectNoLink(await rig.resume(rig.hostSeat, 'one move short'),
            'PLAYING', 'resume one move short of the win');
        await rig.drop(rig.numbers, 'both drop mid game');
        for (final int n in rig.numbers) {
          rig.expectNoLink(await rig.resume(n, 'back mid game'), 'PLAYING',
              'seat $n back after both dropped mid game');
        }
        expect(rig.store.calls, 0,
            reason: 'expected no save before the game ended, got '
                '${rig.store.calls} [${rig.ctx('mid game')}]');
      }, ruleset: ruleset);
    }
  });

  group('case 5: the old link never shows on the next game', () {
    /// Both seats of a finished two-seat room accept a rematch; returns the
    /// new game id. Every lobby snapshot on the way is checked.
    Future<String> rematch(_Rig rig) async {
      final int host = rig.hostSeat;
      final int guest = rig.otherSeat;
      rig.seats[host]!.client.send('rematch', <String, Object?>{});
      for (final int n in rig.numbers) {
        rig.expectNoLink(
            _d(await rig.read(rig.seats[n]!.client, 'room', 'rematch asked')),
            'LOBBY',
            'rematch lobby broadcast to seat $n');
      }
      rig.expectNoLink(await rig.resume(guest, 'resume in rematch lobby'),
          'LOBBY', 'resume in the rematch lobby');
      // The second acceptance starts the game by itself.
      rig.seats[guest]!.client.send('rematch', <String, Object?>{});
      for (final int n in rig.numbers) {
        rig.expectNoLink(
            _d(await rig.read(rig.seats[n]!.client, 'room', 'rematch accept')),
            'LOBBY',
            'room that records the last acceptance, seat $n');
      }
      final String gameId = await rig.readStart('rematch start');
      for (final int n in rig.numbers) {
        rig.expectNoLink(await rig.resume(n, 'resume in rematch game'),
            'PLAYING', 'seat $n resumes in the rematch game');
      }
      return gameId;
    }

    _scenario(
        '5 the rematch lobby and game have no link, the second finish has the '
        'second link', (rig) async {
      await rig.seat(2);
      final String firstId = await rig.startGame();
      final String first = await rig.winByMove(rig.hostSeat);
      rig.expectStored(first, firstId, 'first game');
      final String secondId = await rematch(rig);
      final String second =
          await rig.winByMove(rig.otherSeat, step: 'second win');
      rig.expectStored(second, secondId, 'second game');
      expect(second, isNot(first),
          reason: 'expected a new link for the second game, got "$second" '
              'again [${rig.ctx('second win')}]');
      for (final int n in rig.numbers) {
        rig.expectLink(await rig.resume(n, 'resume after second game'), second,
            'seat $n resumes after the second game');
      }
    });

    _scenario(
        '5 first record saved, second not: the second finish carries an empty url, '
        'never the first link', (rig) async {
      await rig.seat(2);
      final String firstId = await rig.startGame();
      final String first = await rig.winByMove(rig.hostSeat);
      rig.expectStored(first, firstId, 'first game');
      await rematch(rig);
      final String second =
          await rig.winByMove(rig.otherSeat, step: 'second win');
      expect(second, '',
          reason: 'expected the second game_over.verify_url "", got '
              '"$second" [${rig.ctx('second win')}]');
      for (final int n in rig.numbers) {
        rig.expectLink(await rig.resume(n, 'resume after second game'), '',
            'seat $n resumes after the second game');
      }
    }, plan: <_Save>[_Save.keeps, _Save.refuses]);

    _scenario(
        '5 first record not saved, second saved: the second finish carries '
        'its link, not the stale empty url', (rig) async {
      await rig.seat(2);
      await rig.startGame();
      final String first = await rig.winByMove(rig.hostSeat);
      expect(first, '',
          reason: 'expected the first game_over.verify_url "", got "$first" '
              '[${rig.ctx('first win')}]');
      final String secondId = await rematch(rig);
      final String second =
          await rig.winByMove(rig.otherSeat, step: 'second win');
      rig.expectStored(second, secondId, 'second game');
      rig.expectLink(await rig.resume(rig.hostSeat, 'resume'), second,
          'resume after the second game');
    }, plan: <_Save>[_Save.refuses, _Save.keeps]);
  });
}
