// docs/PROTOCOL.md section 54: the server's own counts.
//
// The store is driven directly for the calendar (weeks, returning players,
// deletes) and through a real registry or WireServer for the events. Every
// date comes from a FakeClock; 2026-12-01 is a Tuesday, the first day of a
// week.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/metrics_store.dart';
import 'package:ludo_server/src/registry.dart'
    show PlayComputerOk, PlayComputerResult;
import 'package:test/test.dart';

import 'c750_harness.dart' show CutProxy;
import 'support/c700_harness.dart';
import 'support/c720_jwt.dart' show ServerProcess;
import 'support/test_install.dart';

const String _salt = 'counts-test-salt-0123456789-abcdefghijk';
final DateTime _tuesday = DateTime.utc(2026, 12, 1, 12);

late Directory _dir;
late FakeClock _clock;
final List<String> _log = <String>[];

MetricsStore _store({FakeClock? clock}) => MetricsStore(
      clock: clock ?? _clock,
      dir: _dir.path,
      salt: _salt,
      log: _log.add,
    );

File get _file => File('${_dir.path}/$metricsFileName');
File get _weeklyFile => File('${_dir.path}/$metricsWeeklyFileName');

Map<String, Object?> _json(File file) =>
    jsonDecode(file.readAsStringSync()) as Map<String, Object?>;

/// The row of `weekly.json` whose week starts on [from].
Map<String, Object?> _week(String from) =>
    (_json(_weeklyFile)['weeks']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .singleWhere((Map<String, Object?> row) => row['from'] == from);

/// Every day's totals added together.
Map<String, int> _totals() {
  final Map<String, int> out = <String, int>{};
  for (final Object? day
      in (_json(_file)['days']! as Map<String, Object?>).values) {
    (day! as Map<String, Object?>).forEach((String key, Object? n) {
      out[key] = (out[key] ?? 0) + (n! as int);
    });
  }
  return out;
}

int _sum(Map<String, int> totals, String start) => totals.entries
    .where((MapEntry<String, int> e) => e.key.startsWith(start))
    .fold(0, (int n, MapEntry<String, int> e) => n + e.value);

void _play(MetricsStore store, List<String?> installs) => store.gameStarted(
      mode: modeFriends,
      installs: installs,
      computers: 0,
      rematch: false,
    );

RoomRegistry _registry(MetricsStore? store, {String ruleset = '2026-10'}) =>
    RoomRegistry(clock: _clock, secure: Random(7), ruleset: ruleset)
      ..metrics = store;

/// A friends' room of two, both seated, not started.
(Room, Seat, Seat) _pairUp(RoomRegistry registry, {bool byLink = false}) {
  final CreateOk made = registry.createRoom(
    name: 'Rana Host',
    players: 2,
    rules: const RulesConfig(),
    install: freshTestInstall(),
    ip: '203.0.113.7',
  ) as CreateOk;
  final JoinOk joined = registry.joinRoom(
    code: byLink ? null : made.room.code,
    link: byLink ? made.room.linkId : null,
    name: 'Omar Guest',
    install: freshTestInstall(),
    ip: '203.0.113.8',
  ) as JoinOk;
  return (made.room, made.seat, joined.seat);
}

/// Lets the turn timer play the running game to its end.
void _playOut(RoomRegistry registry, Room room) {
  for (int step = 0; step < 20000; step++) {
    if (room.state != RoomState.playing) {
      return;
    }
    _clock.advance(const Duration(minutes: 1));
    registry.expireTurns();
  }
  fail('the game did not end within 20000 timer steps');
}

/// Passes bytes both ways until [silent], then drops what the client sends
/// while both sockets stay open: a phone out of coverage.
class _SilentProxy {
  _SilentProxy._(this._server, int target) {
    _server.listen((Socket client) async {
      final Socket up =
          await Socket.connect(InternetAddress.loopbackIPv4, target);
      _sockets.addAll(<Socket>[client, up]);
      client.listen(
        (List<int> bytes) {
          if (!silent) {
            up.add(bytes);
          }
        },
        onError: (Object _) {},
      );
      up.listen(client.add, onError: (Object _) {});
    });
  }

  final ServerSocket _server;
  final List<Socket> _sockets = <Socket>[];
  bool silent = false;

  static Future<_SilentProxy> start(int target) async => _SilentProxy._(
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
        target,
      );

  Uri get uri =>
      Uri(scheme: 'ws', host: '127.0.0.1', port: _server.port, path: '/');

  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

void main() {
  setUp(() {
    _dir = Directory.systemTemp.createTempSync('counts_');
    _clock = FakeClock(_tuesday);
    _log.clear();
  });

  tearDown(() => _dir.deleteSync(recursive: true));

  group('item 1, the switch', () {
    test('an empty or missing salt is counting off and writes nothing', () {
      for (final String? salt in <String?>[null, '']) {
        expect(
          configureMetrics(clock: _clock, dir: _dir.path, salt: salt),
          isNull,
        );
      }
      expect(_dir.listSync(), isEmpty);
    });

    test('a short salt, one with whitespace, or no directory is refused', () {
      Matcher names(String variable) => throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              contains(variable),
            ),
          );
      expect(
        () => configureMetrics(clock: _clock, dir: _dir.path, salt: 'a' * 31),
        names('LUDO_METRICS_SALT'),
      );
      expect(
        () => configureMetrics(
          clock: _clock,
          dir: _dir.path,
          salt: '${'a' * 32} b',
        ),
        names('LUDO_METRICS_SALT'),
      );
      expect(
        () => configureMetrics(clock: _clock, salt: _salt),
        names('LUDO_METRICS_DIR'),
      );
    });

    test('a registry with no store plays as before', () {
      final RoomRegistry registry = _registry(null);
      final (Room room, Seat host, _) = _pairUp(registry);
      expect(
        registry.startGame(code: room.code, seatToken: host.seatToken),
        isA<StartOk>(),
      );
      registry
        ..reap()
        ..closeMetrics();
      expect(_dir.listSync(), isEmpty);
    });

    test('the server says which it is, and refuses a bad salt', () async {
      final ServerProcess off =
          await ServerProcess.start(<String, String>{'PORT': '0'});
      await off.port;
      await off.stop();
      expect(off.stdoutText, contains('counts: off'));

      final ServerProcess on = await ServerProcess.start(<String, String>{
        'PORT': '0',
        'LUDO_METRICS_DIR': _dir.path,
        'LUDO_METRICS_SALT': _salt,
      });
      await on.port;
      await on.stop();
      expect(on.stdoutText, contains('counts: on'));
      expect(on.allOutput, isNot(contains(_salt)));
      expect(_file.existsSync(), isTrue);

      final ServerProcess bad = await ServerProcess.start(<String, String>{
        'PORT': '0',
        'LUDO_METRICS_DIR': _dir.path,
        'LUDO_METRICS_SALT': 'short-secret',
      });
      expect(await bad.waitForExit(), 64);
      expect(bad.stderrText, contains('LUDO_METRICS_SALT'));
      expect(bad.allOutput, isNot(contains('short-secret')));
      expect(bad.stdoutText, isNot(contains('listening on port')));
    });
  });

  group('item 2, the events', () {
    test('a friends game: made, joined, started, finished, played again', () {
      final MetricsStore store = _store();
      final RoomRegistry registry = _registry(store);
      final (Room room, Seat host, Seat guest) = _pairUp(registry);
      registry.startGame(code: room.code, seatToken: host.seatToken);
      _playOut(registry, room);
      expect(room.state, RoomState.finished);
      final int rolls = room.rollCount;

      for (final Seat seat in <Seat>[host, guest]) {
        final RematchResult again = registry.rematch(
          code: room.code,
          seatToken: seat.seatToken,
        );
        if (again is RematchOk && again.autoStart) {
          registry.startRematchAuto(room);
        }
      }
      expect(room.state, RoomState.playing);
      store.close();

      final Map<String, int> totals = _totals();
      expect(totals['room_created mode=friends seats=2'], 1);
      expect(totals['player_joined via=code'], 1);
      expect(
        totals['game_started mode=friends humans=2 computers=0 rematch=0'],
        1,
      );
      expect(
        totals['game_started mode=friends humans=2 computers=0 rematch=1'],
        1,
      );
      expect(totals['game_finished mode=friends'], 1);
      expect(totals['finished_rolls mode=friends'], rolls);
      expect(totals['finished_minutes mode=friends'], greaterThan(0));
      expect(_sum(totals, 'game_abandoned'), 0);
    });

    test('a link join, and an open room', () {
      final MetricsStore store = _store();
      final RoomRegistry registry = _registry(store);
      _pairUp(registry, byLink: true);
      registry.createRoom(
        name: 'Host',
        players: 4,
        rules: const RulesConfig(),
        install: freshTestInstall(),
        open: true,
      );
      store.close();
      final Map<String, int> totals = _totals();
      expect(totals['player_joined via=link'], 1);
      expect(totals['room_created mode=friends seats=2'], 1);
      expect(totals['room_created mode=open seats=4'], 1);
    });

    test('a game against the computer is not a friends game', () {
      final MetricsStore store = _store();
      final RoomRegistry registry = _registry(store);
      final PlayComputerResult made = registry.playComputer(
        name: 'Solo',
        players: 4,
        clientSeed: null,
        install: freshTestInstall(),
      );
      expect(made, isA<PlayComputerOk>());
      store.close();
      final Map<String, int> totals = _totals();
      expect(totals['room_created mode=computer seats=4'], 1);
      expect(
        totals['game_started mode=computer humans=1 computers=3 rematch=0'],
        1,
      );
      expect(_sum(totals, 'player_joined'), 0);
      final Map<String, Object?> week = _week('2026-12-01');
      expect(week['players'], 1);
      expect(week['friend_rooms'], 0);
      expect(week['friend_rooms_played'], 0);
    });

    test('a game the others left is abandoned, not finished', () {
      final MetricsStore store = _store();
      final RoomRegistry registry = _registry(store, ruleset: '2026-11');
      final (Room room, Seat host, Seat guest) = _pairUp(registry);
      registry
        ..startGame(code: room.code, seatToken: host.seatToken)
        ..leaveRoom(code: room.code, seatToken: guest.seatToken);
      expect(room.state, RoomState.finished);
      store.close();
      final Map<String, int> totals = _totals();
      expect(totals['game_abandoned mode=friends reason=absence'], 1);
      expect(_sum(totals, 'game_finished'), 0);
    });

    test('a game and a lobby nobody came back to', () {
      final MetricsStore store = _store();
      final RoomRegistry registry = _registry(store);
      final (Room room, Seat host, _) = _pairUp(registry);
      registry.startGame(code: room.code, seatToken: host.seatToken);
      registry.createRoom(
        name: 'Alone',
        players: 2,
        rules: const RulesConfig(),
        install: freshTestInstall(),
      );
      _clock.advance(const Duration(hours: 7));
      registry.reap();
      store.close();
      final Map<String, int> totals = _totals();
      expect(totals['game_abandoned mode=friends reason=idle'], 1);
      expect(_sum(totals, 'lobby_expired mode=friends humans=1'), 1);
    });

    test('an accepted knock is a code, and the waiting line is public',
        () async {
      final C700Rig rig = C700Rig('counts-joins');
      await rig.boot();
      try {
        final MetricsStore store = _store(clock: rig.clock);
        rig.registry.metrics = store;
        final Held friends = await rig.host(approval: true);
        await rig.joinApproved(friends, rig.dev('knocker'));
        await rig.host(open: true);
        await rig.findSeat(rig.dev('stranger'), row: 'counts');
        store.close();
      } finally {
        await rig.dispose();
      }
      final Map<String, int> totals = _totals();
      expect(totals['player_joined via=code'], 1);
      expect(totals['player_joined via=public'], 1);
      expect(_sum(totals, 'player_joined'), 2);
    });

    test('connections during a game: the network, the app, and the return',
        () async {
      final C700Rig rig = C700Rig('counts-connections');
      await rig.boot();
      final CutProxy proxy = await CutProxy.start(rig.server.port);
      try {
        final MetricsStore store = _store(clock: rig.clock);
        rig.registry.metrics = store;
        final Held host = await rig.host(players: 2);
        final C700Client guest =
            await C700Client.connect(proxy.uri, rig.freshIp(), 'cut-guest');
        rig.clients.add(guest);
        guest.send('join_room', <String, Object?>{
          'code': host.code,
          'name': 'Guest',
          'install': freshTestInstall(),
        });
        final String token =
            fd(await guest.untilType('seat_assigned'))['seat_token']! as String;
        host.c.send('start_game', <String, Object?>{});
        await host.c.untilType('turn');

        proxy.cut();
        await host.c.untilType('presence');
        final C700Client back = await rig.open(rig.freshIp(), 'back-guest');
        back.send('resume', <String, Object?>{
          'code': host.code,
          'seat_token': token,
        });
        await host.c.untilType('presence');
        await back.close();
        await host.c.untilType('presence');

        // Stopping the server closes the host's socket too: not a loss.
        await rig.server.close();
      } finally {
        await proxy.close();
        await rig.dispose();
      }
      final Map<String, int> totals = _totals();
      expect(totals['connection_lost mode=friends by=network'], 1);
      expect(totals['connection_lost mode=friends by=app'], 1);
      expect(totals['connection_resumed mode=friends'], 1);
      expect(_sum(totals, 'connection_'), 3);
      expect(totals['game_abandoned mode=friends reason=restart'], 1);
    });
  });

  test('item 2: a phone that went silent is the network, not the app',
      () async {
    final C700Rig rig = C700Rig('counts-silent');
    await rig.boot();
    // The guest's server pings every 200 ms; its pongs stop arriving.
    final WireServer pinging = WireServer(
      registry: rig.registry,
      rateLimiter: RateLimiter(clock: rig.clock),
      clock: rig.clock,
      automaticTurnExpiry: false,
      keepaliveInterval: const Duration(milliseconds: 200),
    );
    await pinging.start(address: InternetAddress.loopbackIPv4, port: 0);
    final _SilentProxy proxy = await _SilentProxy.start(pinging.port);
    try {
      final MetricsStore store = _store(clock: rig.clock);
      rig.registry.metrics = store;
      final Held host = await rig.host(players: 2);
      final C700Client guest =
          await C700Client.connect(proxy.uri, rig.freshIp(), 'silent-guest');
      rig.clients.add(guest);
      guest.send('join_room', <String, Object?>{
        'code': host.code,
        'name': 'Guest',
        'install': freshTestInstall(),
      });
      await guest.untilType('seat_assigned');
      host.c.send('start_game', <String, Object?>{});
      await host.c.untilType('turn');
      final Room room = rig.registry.lookup(host.code)!;
      expect(room.seats.every((Seat s) => s.connected), isTrue);

      proxy.silent = true;
      final Stopwatch waited = Stopwatch()..start();
      while (room.seats.every((Seat s) => s.connected)) {
        if (waited.elapsed > const Duration(seconds: 10)) {
          fail('the silent guest was still connected after 10 s');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      store.close();
    } finally {
      await proxy.close();
      await pinging.close();
      await rig.dispose();
    }
    final Map<String, int> totals = _totals();
    expect(totals['connection_lost mode=friends by=network'], 1);
    expect(_sum(totals, 'connection_lost'), 1);
  });

  test('item 3: a stopping server counts its running games once', () {
    final MetricsStore store = _store();
    final RoomRegistry registry = _registry(store);
    final (Room room, Seat host, _) = _pairUp(registry);
    registry
      ..startGame(code: room.code, seatToken: host.seatToken)
      ..closeMetrics()
      ..closeMetrics();
    store.connectionLost(mode: modeFriends, lost: true);
    expect(_totals()['game_abandoned mode=friends reason=restart'], 1);
    expect(_sum(_totals(), 'connection_lost'), 0);
  });

  group('item 4, coming back', () {
    test('day 1, day 7 and any day in between', () {
      final MetricsStore store = _store();
      _play(store, <String?>['install-a', 'install-b', 'install-c', null]);
      _clock.advance(const Duration(days: 1));
      _play(store, <String?>['install-a', 'install-a']);
      _clock.advance(const Duration(days: 6));
      _play(store, <String?>['install-a', 'install-b', 'install-d']);
      store.sweep();
      Map<String, Object?> first = _week('2026-12-01');
      expect(first['full_week'], isTrue);
      expect(first['back_final'], isFalse);

      _clock.advance(const Duration(days: 7));
      store.sweep();
      first = _week('2026-12-01');
      expect(first['to'], '2026-12-07');
      expect(first['players'], 3);
      expect(first['new_players'], 3);
      expect(first['back_day_1'], 1);
      expect(first['back_day_7'], 2);
      expect(first['back_within_7_days'], 2);
      expect(first['back_final'], isTrue);
      expect(first['players_without_id'], 1);

      final Map<String, Object?> second = _week('2026-12-08');
      expect(second['players'], 3);
      expect(second['new_players'], 1);
      expect(second['back_day_1'], 0);
    });

    test('a day turns at midnight UTC+3', () {
      _clock = FakeClock(DateTime.utc(2026, 12, 7, 20, 59));
      final MetricsStore store = _store();
      _play(store, <String?>['install-a']);
      _clock.advance(const Duration(minutes: 1));
      _play(store, <String?>['install-a']);
      store.close();
      expect(_week('2026-12-01')['players'], 1);
      expect(_week('2026-12-01')['back_day_1'], 1);
      expect(_week('2026-12-08')['players'], 1);
      expect(_week('2026-12-08')['new_players'], 0);
    });

    test('a week counting began inside of is never a full one', () {
      _clock = FakeClock(DateTime.utc(2026, 12, 2, 12));
      final MetricsStore store = _store();
      _clock.advance(const Duration(days: 13));
      store.sweep();
      expect(_week('2026-12-01')['full_week'], isFalse);
      expect(_week('2026-12-08')['full_week'], isTrue);
    });
  });

  group('item 5, how long', () {
    test('a device goes 60 days after its last game; the row stays', () {
      final MetricsStore store = _store();
      _play(store, <String?>['install-a']);
      _clock.advance(const Duration(minutes: 1));
      store.sweep();
      _clock.advance(const Duration(days: 59));
      store.sweep();
      expect(_json(_file)['devices'], hasLength(1));
      _clock.advance(const Duration(days: 1));
      store.sweep();
      expect(_json(_file)['devices'], isEmpty);
      expect(_week('2026-12-01')['players'], 1);
      expect(_json(_file)['days'], hasLength(1));
      _clock.advance(const Duration(days: 30));
      store.sweep();
      expect(_json(_file)['days'], isEmpty);
      expect(_week('2026-12-01')['players'], 1);
    });

    test('a restart loses nothing, and deletes what fell due meanwhile', () {
      final MetricsStore store = _store();
      _play(store, <String?>['install-a']);
      store.close();
      final String before = _file.readAsStringSync();
      final MetricsStore again = _store();
      expect(jsonDecode(_file.readAsStringSync()), jsonDecode(before));
      _clock.advance(const Duration(days: 1));
      _play(again, <String?>['install-a']);
      again.close();
      expect(_week('2026-12-01')['back_day_1'], 1);
      expect(_week('2026-12-01')['new_players'], 1);

      _clock.advance(const Duration(days: 60));
      _store();
      expect(_json(_file)['devices'], isEmpty);
    });

    test('writes at most once a minute', () {
      final MetricsStore store = _store();
      _play(store, <String?>['install-a']);
      _clock.advance(const Duration(seconds: 59));
      store.sweep();
      expect(_json(_file)['devices'], isEmpty);
      _clock.advance(const Duration(seconds: 1));
      store.sweep();
      expect(_json(_file)['devices'], hasLength(1));
    });

    test('a file that does not parse is moved aside, and counting starts', () {
      _file.writeAsStringSync('{"v":1,');
      final MetricsStore store = _store();
      _play(store, <String?>['install-a']);
      store.close();
      expect(_log.single, contains('moved aside'));
      expect(
        _dir.listSync().where((FileSystemEntity f) => f.path.contains('.bad-')),
        hasLength(1),
      );
      expect(_json(_file)['devices'], hasLength(1));
    });
  });

  test('item 6: no name, room, address, install or salt is ever kept', () {
    final MetricsStore store = _store();
    final RoomRegistry registry = _registry(store);
    final (Room room, Seat host, _) = _pairUp(registry);
    registry.startGame(code: room.code, seatToken: host.seatToken);
    final String install = registry.chatInstallOf(room, host.seatToken)!;
    store.close();
    final String kept = _file.readAsStringSync();
    final String weekly = _weeklyFile.readAsStringSync();
    for (final String secret in <String>[
      install,
      'Rana',
      'Omar',
      room.linkId,
      '203.0.113',
      host.seatToken,
      _salt,
      // The strike store's key for the same install is another hash.
      registry.strikes.key(install),
    ]) {
      expect(kept, isNot(contains(secret)));
      expect(weekly, isNot(contains(secret)));
    }
    // A room code is short enough to turn up inside a hash by chance, so the
    // counts are read by shape: words and small numbers, nothing free.
    expect(
      _totals().keys,
      everyElement(matches(RegExp(r'^[a-z_]+( [a-z]+=([a-z]+|\d))*$'))),
    );
    final Iterable<String> hashes =
        (_json(_file)['devices']! as Map<String, Object?>).keys;
    expect(hashes, hasLength(2));
    for (final String hash in hashes) {
      expect(hash, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(weekly, isNot(contains(hash)));
    }
  });
}
