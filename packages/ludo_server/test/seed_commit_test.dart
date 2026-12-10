// docs/FAIRNESS.md section 2.5 and docs/PROTOCOL.md section 45: the game id
// and the seed of a seat that sent none follow from `chain_commit`, which
// every player has before any seed is sent, and a game against the computer
// can wait for its player's seed.
//
// Real sockets and the fake clock of the c705 rig. Every scenario prints its
// name and seeds when it fails.

import 'dart:convert';

import 'package:fair_dice/fair_dice.dart';
import 'package:test/test.dart';

import 'c705_computer_seats_test.dart'
    show C705Rig, Game705, c705Scenario, playComputer, winNow;
import 'support/c700_harness.dart';

const String _file = 'seed_commit_test.dart';

void _scenario(String name, Future<void> Function(C705Rig r) body) =>
    c705Scenario(name, body, file: _file);

/// Sends `play_computer` with [extra] and returns the socket and the id.
Future<(C700Client, String)> _ask(
  C705Rig r, {
  int players = 4,
  Map<String, Object?> extra = const <String, Object?>{},
}) async {
  final C700Client c = await r.open(r.freshIp(), 'pc');
  final String id = c.send('play_computer', <String, Object?>{
    'name': 'Ann',
    'players': players,
    'install': r.freshInstall('pc'),
    ...extra,
  });
  return (c, id);
}

List<String> _types(List<Map<String, Object?>> frames) =>
    <String>[for (final Map<String, Object?> f in frames) f['t']! as String];

Map<String, Object?> _firstOf(List<Map<String, Object?>> frames, String t) =>
    fd(frames.firstWhere((Map<String, Object?> f) => f['t'] == t));

/// `client_seeds` as seat to seed.
Map<int, String> _seedsOf(String joined) => <int, String>{
      for (final String e in joined.split('|'))
        int.parse(e.substring(0, e.indexOf(':'))):
            e.substring(e.indexOf(':') + 1),
    };

void main() {
  _scenario('SC-01 await_seed: the room first, the game on the seed',
      (C705Rig r) async {
    final (C700Client c, String id) =
        await _ask(r, extra: <String, Object?>{'await_seed': true});
    final List<Map<String, Object?>> lobby = await c.sync();
    expect(_types(lobby), <String>['seat_assigned', 'room'],
        reason: 'nothing may start before the seed; got ${fdescAll(lobby)}');
    expect(lobby.last['re'], id);
    final Map<String, Object?> room = fd(lobby.last);
    expect(room['state'], 'LOBBY');
    expect((room['seats']! as List<Object?>).length, 4);
    for (final Object? s in room['seats']! as List<Object?>) {
      expect((s! as Map<String, Object?>)['client_seed'], isNull,
          reason: 'no seat has a seed yet: $s');
    }
    final String commit = room['chain_commit']! as String;

    final String seedId =
        c.send('set_seed', <String, Object?>{'client_seed': 'ann-own-seed'});
    final List<Map<String, Object?>> frames = await c.sync();
    expect(
      _types(frames).take(6).toList(),
      <String>[
        'seat_seed',
        'seat_seed',
        'seat_seed',
        'seat_seed',
        'game_started',
        'turn',
      ],
      reason: 'got ${fdescAll(frames)}',
    );
    expect(frames.first['re'], seedId);
    expect(fd(frames.first)['origin'], 'player');
    for (final Map<String, Object?> f in frames.skip(1)) {
      expect(f.containsKey('re'), isFalse, reason: fdesc(f));
    }
    int? seq;
    for (final Map<String, Object?> f in frames) {
      final int now = fd(f)['seq']! as int;
      expect(seq == null || now == seq + 1, isTrue,
          reason: 'seq must climb by one; got ${fdescAll(frames)}');
      seq = now;
    }

    final Map<String, Object?> started = _firstOf(frames, 'game_started');
    expect(started['game_id'], gameIdForChain(commit));
    expect(_seedsOf(started['client_seeds']! as String), <int, String>{
      0: 'ann-own-seed',
      for (final int s in <int>[1, 2, 3]) s: seatSeedForChain(commit, s),
    });
  });

  for (final String seed in <String>['seed-one', 'seed-two']) {
    _scenario('SC-02 the player\'s seed $seed does not move the rest',
        (C705Rig r) async {
      // The rig's secret source is seeded, so both runs share one chain.
      final (C700Client c, _) =
          await _ask(r, extra: <String, Object?>{'await_seed': true});
      final String commit =
          _firstOf(await c.sync(), 'room')['chain_commit']! as String;
      c.send('set_seed', <String, Object?>{'client_seed': seed});
      final Map<String, Object?> started =
          _firstOf(await c.sync(), 'game_started');
      expect(started['game_id'], gameIdForChain(commit));
      final Map<int, String> seeds =
          _seedsOf(started['client_seeds']! as String);
      expect(seeds.remove(0), seed);
      expect(seeds, <int, String>{
        for (final int s in <int>[1, 2, 3]) s: seatSeedForChain(commit, s),
      });
    });
  }

  _scenario('SC-03 a second set_seed after the start is refused',
      (C705Rig r) async {
    final (C700Client c, _) =
        await _ask(r, players: 2, extra: <String, Object?>{'await_seed': true});
    await c.sync();
    c.send('set_seed', <String, Object?>{'client_seed': 'first'});
    await c.sync();
    final String id =
        c.send('set_seed', <String, Object?>{'client_seed': 'second'});
    final Map<String, Object?> error =
        (await c.sync()).firstWhere((Map<String, Object?> f) => f['re'] == id);
    expect(error['t'], 'error', reason: fdesc(error));
  });

  for (final (String what, Map<String, Object?> extra)
      in <(String, Map<String, Object?>)>[
    ('a number', <String, Object?>{'await_seed': 1}),
    ('null', <String, Object?>{'await_seed': null}),
    (
      'true beside a client_seed',
      <String, Object?>{'await_seed': true, 'client_seed': 'x'},
    ),
  ]) {
    _scenario('SC-04 await_seed as $what is BAD_FIELD', (C705Rig r) async {
      final (C700Client c, String id) = await _ask(r, extra: extra);
      final Map<String, Object?> f = (await c.sync()).single;
      expect(f['t'], 'error', reason: fdesc(f));
      expect(fd(f)['code'], 'BAD_FIELD');
      expect(f['re'], id);
    });
  }

  _scenario('SC-05 await_seed false starts at once, as without it',
      (C705Rig r) async {
    final (C700Client c, _) =
        await _ask(r, extra: <String, Object?>{'await_seed': false});
    expect(_types(await c.sync()), contains('game_started'));
  });

  _scenario('SC-06 a host with no seed of its own gets the derived one',
      (C705Rig r) async {
    final Game705 g = await playComputer(r, players: 4);
    final String commit = g.room['chain_commit']! as String;
    final Map<String, Object?> started = _firstOf(g.start, 'game_started');
    expect(started['game_id'], gameIdForChain(commit));
    expect(_seedsOf(started['client_seeds']! as String), <int, String>{
      for (final int s in <int>[0, 1, 2, 3]) s: seatSeedForChain(commit, s),
    });
  });

  for (final (String what, Map<String, Object?> extra, int format)
      in <(String, Map<String, Object?>, int)>[
    ('a seed sent before the room', <String, Object?>{'client_seed': 'x'}, 1),
    ('no seed at all', <String, Object?>{}, 2),
    ('a seed sent after the room', <String, Object?>{'await_seed': true}, 2),
  ]) {
    _scenario('SC-07 the record of a game with $what is format $format',
        (C705Rig r) async {
      final (C700Client c, String id) = await _ask(r, players: 2, extra: extra);
      List<Map<String, Object?>> seen = await c.sync();
      if (extra.containsKey('await_seed')) {
        c.send('set_seed', <String, Object?>{'client_seed': 'x'});
        seen = <Map<String, Object?>>[...seen, ...await c.sync()];
      }
      final String gameId =
          _firstOf(seen, 'game_started')['game_id']! as String;
      await winNow(r, Game705(c, id, seen, r.clock.now));
      final String? text = r.registry.verifyStore.load(gameId);
      expect(text, isNotNull, reason: 'no record for $gameId');
      expect((jsonDecode(text!) as Map<String, Object?>)['format'], format);
    });
  }
}
