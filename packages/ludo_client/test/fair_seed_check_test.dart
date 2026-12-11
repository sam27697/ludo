// docs/FAIRNESS.md section 2.5 as the app checks it: the game id and the
// seeds the server added follow from `chain_commit`, the commitment is the
// one this phone saw before it sent its seed, and this phone's seat rolled
// with that seed. Every transcript is built with packages/fair_dice, and
// every roll is drawn from the id and seeds the transcript states, so only
// the input under test can fail it.

import 'dart:convert';

import 'package:fair_dice/fair_dice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/fair_check.dart';
import 'package:ludo_client/src/net/frame.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

final DiceChain _chain = DiceChain.build(
  List<int>.generate(32, (int i) => (i * 5 + 11) & 0xff),
  chainLength: 16,
);
final String _commit = _chain.commit;

Frame _frame(String type, Map<String, Object?> data) =>
    Frame(type: type, id: 'fair-seed-$type', data: data);

List<Frame> _game({
  String? gameId,
  required Map<int, String> seeds,
  DiceChain? chain,
}) {
  final DiceChain dice = chain ?? _chain;
  final String id = gameId ?? gameIdForChain(dice.commit);
  final String joined = seeds.entries
      .map((MapEntry<int, String> e) => '${e.key}:${e.value}')
      .join('|');
  return <Frame>[
    _frame('game_started', <String, Object?>{
      'game_id': id,
      'client_seeds': joined,
    }),
    for (int k = 1; k <= 6; k++)
      _frame('rolled', <String, Object?>{
        'k': k,
        'reveal': dice.reveal(k),
        'value': drawDie(dice.reveal(k), id, joined, k, 0),
      }),
  ];
}

FairSeedPin _pin({String? commit, List<String> seeds = const <String>[]}) =>
    FairSeedPin(chainCommit: commit ?? _commit)..seeds.addAll(seeds);

String _derived(int seat) => seatSeedForChain(_commit, seat);

class _NoNet {
  _NoNet(this.transport);
  final FakeTransport transport;
  Future<WireTransport> call(Uri url) async => transport;
}

// A second chain, the one a rematch of the same room is played on.
final DiceChain _chain2 = DiceChain.build(
  List<int>.generate(32, (int i) => (i * 7 + 3) & 0xff),
  chainLength: 16,
);

const String _hostSeed = 'host-seed';

/// A room snapshot as the server sends it, for a LOBBY with the seats given.
Map<String, Object?> _roomJson({
  required int seq,
  required List<Map<String, Object?>> seats,
  String code = 'K7M2QP',
  int players = 2,
  String? commit,
  int chainIndex = 0,
}) => <String, Object?>{
  'code': code,
  'state': 'LOBBY',
  'host_seat': 0,
  'players': players,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': commit ?? _commit,
  'chain_index': chainIndex,
  'game_id': null,
  'client_seeds': null,
  'seats': seats,
  'turn': null,
  'winner': null,
  'seq': seq,
};

Map<String, Object?> _seatJson(
  int seat, {
  String? seed,
  String? origin,
  bool bot = false,
}) => <String, Object?>{
  'seat': seat,
  'name': bot ? 'Zuzu' : 'Sam',
  if (bot) 'bot': 1,
  'connected': true,
  'tokens': const <int>[-1, -1, -1, -1],
  'client_seed': seed,
  'seed_origin': origin,
};

/// A RoomController over FakeTransport with the helpers every case below
/// shares. [next] hands the controller one transport per connection it opens.
class _Rig {
  _Rig(this.tester) {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    transports.add(FakeTransport());
    controller = RoomController(
      serverUrl: Uri.parse('wss://fair-seed.invalid/ws'),
      connect: (Uri url) async => transports[_opened++],
      autoReconnectDelays: const <Duration>[],
    );
    addTearDown(() async {
      controller.dispose();
      await tester.pump(const Duration(seconds: 11));
    });
  }

  final WidgetTester tester;
  late final RoomController controller;
  final List<FakeTransport> transports = <FakeTransport>[];
  int _opened = 0;
  int _pushed = 0;

  FakeTransport get live => transports.last;

  Future<void> settle() async {
    for (int i = 0; i < 3; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
    }
  }

  List<Map<String, Object?>> sent([FakeTransport? on]) =>
      <Map<String, Object?>>[
        for (final String s in (on ?? live).sentRaw)
          jsonDecode(s) as Map<String, Object?>,
      ];

  void push(String t, Map<String, Object?> d, {String? re}) {
    _pushed++;
    live.pushText(
      jsonEncode(<String, Object?>{
        'v': 1,
        't': t,
        'id': 'fair-seed-srv-$t-${_pushed.toString().padLeft(4, '0')}',
        're': ?re,
        'd': d,
      }),
    );
  }

  /// The seeds the phone sent so far, in order, over every connection.
  List<String> seedsSent() => <String>[
    for (final FakeTransport t in transports)
      for (final Map<String, Object?> m in sent(t))
        if (m['t'] == 'set_seed')
          (m['d']! as Map<String, Object?>)['client_seed']! as String,
  ];

  String get trail => <String>[
    for (int i = 0; i < transports.length; i++)
      'connection $i sent ${transports[i].sentRaw}',
  ].join('; ');

  /// A game against the computer: seat 0 is this phone, seat 2 the bot. Opens
  /// the room, lets the phone send its seed, and returns that seed.
  Future<String> openComputerRoom() async {
    final Future<void> opened = controller.playComputer(
      name: 'Sam',
      players: 2,
    );
    await settle();
    final String askId = sent().single['id']! as String;
    push('seat_assigned', <String, Object?>{'seat': 0, 'seat_token': 'tok-fs'});
    push(
      'room',
      _roomJson(
        seq: 0,
        seats: <Map<String, Object?>>[_seatJson(0), _seatJson(2, bot: true)],
      ),
      re: askId,
    );
    await settle();
    await opened;
    expect(seedsSent(), hasLength(1), reason: 'no seed went out: $trail');
    return seedsSent().single;
  }

  /// The server's `seat_seed` broadcast for [seat], one past the room's seq.
  void ackSeed(int seat, String seed, {String origin = 'player'}) {
    push('seat_seed', <String, Object?>{
      'seat': seat,
      'client_seed': seed,
      'origin': origin,
      'seq': controller.room!.seq + 1,
    });
  }

  FairCheck check({
    required Map<int, String> seeds,
    DiceChain? chain,
    Set<int> serverSeats = const <int>{},
  }) {
    final DiceChain dice = chain ?? _chain;
    final RoomSnapshot room = controller.room!;
    return checkFairness(
      chainCommit: dice.commit,
      frames: _game(seeds: seeds, chain: dice),
      serverSeats: serverSeats,
      pin: controller.seedPinOf(room),
      mySeat: controller.seat,
    );
  }
}

void _expectVerdict(FairCheck got, String? reason, String scenario, _Rig rig) {
  final String why =
      '$scenario: expected ${reason ?? 'fair'}, got $got; '
      'pin seeds ${rig.controller.seedPinOf(rig.controller.room!)?.seeds}, '
      'seat ${rig.controller.seat}; ${rig.trail}';
  expect(got.reason, reason, reason: why);
  expect(got.isFair, reason == null, reason: why);
}

void main() {
  group('checkFairness, what the server added', () {
    final Map<String, (FairCheck Function(), String?)> cases =
        <String, (FairCheck Function(), String?)>{
          'an honest game is fair': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'mine', 2: _derived(2)}),
              serverSeats: const <int>{2},
              pin: _pin(seeds: <String>['mine']),
              mySeat: 0,
            ),
            null,
          ),
          'a picked game id is game_id': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(
                gameId: '0123456789abcdef',
                seeds: <int, String>{0: 'mine', 2: _derived(2)},
              ),
              serverSeats: const <int>{2},
            ),
            'game_id',
          ),
          'a picked server seed is seat_seed': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'mine', 2: 'picked'}),
              serverSeats: const <int>{2},
            ),
            'seat_seed',
          ),
          'the derived seed of another seat is seat_seed': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'mine', 2: _derived(1)}),
              serverSeats: const <int>{2},
            ),
            'seat_seed',
          ),
          'another player\'s own seed is not judged': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'mine', 2: 'theirs'}),
              pin: _pin(seeds: <String>['mine']),
              mySeat: 0,
            ),
            null,
          ),
          'a commitment that changed after my seed is commit': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'mine', 2: _derived(2)}),
              serverSeats: const <int>{2},
              pin: _pin(commit: 'e' * 64, seeds: <String>['mine']),
              mySeat: 0,
            ),
            'commit',
          ),
          'a seed at my seat that I did not send is own_seed': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'not-mine', 2: 'theirs'}),
              pin: _pin(seeds: <String>['mine']),
              mySeat: 0,
            ),
            'own_seed',
          ),
          'my second seed, sent after a reconnect, is fair': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'mine-2', 2: 'theirs'}),
              pin: _pin(seeds: <String>['mine-1', 'mine-2']),
              mySeat: 0,
            ),
            null,
          ),
          'my seat with the derived seed, mine never having arrived, is fair': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: _derived(0), 2: 'theirs'}),
              pin: _pin(seeds: <String>['mine']),
              mySeat: 0,
            ),
            null,
          ),
          'no pin, as after the app was closed, is fair': (
            () => checkFairness(
              chainCommit: _commit,
              frames: _game(seeds: <int, String>{0: 'anything', 2: 'x'}),
              mySeat: 0,
            ),
            null,
          ),
        };
    cases.forEach((String name, (FairCheck Function(), String?) c) {
      test(name, () {
        final FairCheck got = c.$1();
        expect(got.reason, c.$2, reason: '$got');
        expect(got.isFair, c.$2 == null, reason: '$got');
        expect(got.rolls, 6);
        expect(got.badK, isNull);
      });
    });
  });

  testWidgets('a game against the computer sends its seed after the room', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final FakeTransport transport = FakeTransport();
    final RoomController controller = RoomController(
      serverUrl: Uri.parse('wss://fair-seed.invalid/ws'),
      connect: _NoNet(transport).call,
      autoReconnectDelays: const <Duration>[],
    );
    addTearDown(() async {
      controller.dispose();
      await tester.pump(const Duration(seconds: 11));
    });
    Future<void> settle() async {
      for (int i = 0; i < 3; i++) {
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
      }
    }

    List<Map<String, Object?>> sent() => <Map<String, Object?>>[
      for (final String s in transport.sentRaw)
        jsonDecode(s) as Map<String, Object?>,
    ];
    void push(String t, Map<String, Object?> d, {String? re}) =>
        transport.pushText(
          jsonEncode(<String, Object?>{
            'v': 1,
            't': t,
            'id': 'fair-seed-srv-$t-0001',
            're': ?re,
            'd': d,
          }),
        );

    final Future<void> opened = controller.playComputer(
      name: 'Sam',
      players: 2,
    );
    await settle();
    expect(sent().map((Map<String, Object?> m) => m['t']).toList(), <String>[
      'play_computer',
    ], reason: 'no seed may go out before the room frame: ${sent()}');
    final Map<String, Object?> ask = sent().single;
    final Map<String, Object?> data = ask['d']! as Map<String, Object?>;
    expect(data['await_seed'], isTrue);
    expect(data, isNot(contains('client_seed')));

    push('seat_assigned', <String, Object?>{'seat': 0, 'seat_token': 'tok-fs'});
    push('room', <String, Object?>{
      'code': 'K7M2QP',
      'state': 'LOBBY',
      'host_seat': 0,
      'players': 2,
      'rules': <String, Object?>{
        'blocks': true,
        'capture_bonus': true,
        'turn_seconds': 45,
      },
      'chain_commit': _commit,
      'chain_index': 0,
      'game_id': null,
      'client_seeds': null,
      'seats': <Map<String, Object?>>[
        for (final int s in <int>[0, 2])
          <String, Object?>{
            'seat': s,
            'name': s == 0 ? 'Sam' : 'Zuzu',
            if (s == 2) 'bot': 1,
            'connected': true,
            'tokens': const <int>[-1, -1, -1, -1],
            'client_seed': null,
            'seed_origin': null,
          },
      ],
      'turn': null,
      'winner': null,
      'seq': 0,
    }, re: ask['id']! as String);
    await settle();
    await opened;

    final List<Map<String, Object?>> seeds = sent()
        .where((Map<String, Object?> m) => m['t'] == 'set_seed')
        .toList();
    expect(seeds, hasLength(1), reason: '${sent()}');
    final String seed =
        (seeds.single['d']! as Map<String, Object?>)['client_seed']! as String;
    final FairSeedPin? pin = controller.seedPinOf(controller.room!);
    expect(pin?.chainCommit, _commit);
    expect(pin?.seeds, <String>{seed});
  });

  group('checkFairness, an acknowledged seed', () {
    testWidgets('acknowledged then derived is own_seed', (
      WidgetTester tester,
    ) async {
      final _Rig rig = _Rig(tester);
      final String seed = await rig.openComputerRoom();
      rig.ackSeed(0, seed);
      await rig.settle();
      expect(
        rig.controller.room!.seats.first.seedOrigin,
        SeedOrigin.player,
        reason: 'the acknowledgement was not reduced: ${rig.trail}',
      );
      _expectVerdict(
        rig.check(
          seeds: <int, String>{0: _derived(0), 2: _derived(2)},
          serverSeats: const <int>{2},
        ),
        'own_seed',
        'seed acknowledged by seat_seed, game carries the derived seed',
        rig,
      );
    });

    testWidgets('acknowledged and kept is fair', (WidgetTester tester) async {
      final _Rig rig = _Rig(tester);
      final String seed = await rig.openComputerRoom();
      rig.ackSeed(0, seed);
      await rig.settle();
      _expectVerdict(
        rig.check(
          seeds: <int, String>{0: seed, 2: _derived(2)},
          serverSeats: const <int>{2},
        ),
        null,
        'seed acknowledged by seat_seed, game carries it',
        rig,
      );
    });

    testWidgets('sent but never acknowledged, then derived, is fair', (
      WidgetTester tester,
    ) async {
      final _Rig rig = _Rig(tester);
      await rig.openComputerRoom();
      _expectVerdict(
        rig.check(seeds: <int, String>{0: _derived(0), 2: _derived(2)}),
        null,
        'seed sent, no seat_seed at all, game carries the derived seed',
        rig,
      );
    });

    testWidgets('a server-origin seat_seed with the derived seed is fair', (
      WidgetTester tester,
    ) async {
      final _Rig rig = _Rig(tester);
      await rig.openComputerRoom();
      rig.ackSeed(0, _derived(0), origin: 'server');
      await rig.settle();
      expect(
        rig.controller.room!.seats.first.seedOrigin,
        SeedOrigin.server,
        reason: 'the server-origin frame was not reduced: ${rig.trail}',
      );
      _expectVerdict(
        rig.check(seeds: <int, String>{0: _derived(0), 2: _derived(2)}),
        null,
        'seed sent, seat_seed origin server with the derived seed',
        rig,
      );
    });

    testWidgets('acknowledged only in a snapshot after a reconnect is '
        'own_seed on the derived seed', (WidgetTester tester) async {
      final _Rig rig = _Rig(tester);
      final String seed = await rig.openComputerRoom();
      // The socket dies before the seat_seed push reaches the phone.
      rig.live.endFromFarSide();
      await rig.settle();
      expect(
        rig.controller.phase,
        RoomPhase.closed,
        reason: 'the drop did not close the room: ${rig.trail}',
      );
      rig.transports.add(FakeTransport());
      final Future<void> back = rig.controller.reconnect();
      await rig.settle();
      final Map<String, Object?> resume = rig.sent().single;
      expect(resume['t'], 'resume', reason: rig.trail);
      rig.push('seat_assigned', <String, Object?>{
        'seat': 0,
        'seat_token': 'tok-fs',
      });
      rig.push(
        'room',
        _roomJson(
          seq: 1,
          seats: <Map<String, Object?>>[
            _seatJson(0, seed: seed, origin: 'player'),
            _seatJson(2, bot: true),
          ],
        ),
        re: resume['id']! as String,
      );
      await rig.settle();
      await back;
      expect(
        rig.controller.phase,
        RoomPhase.connected,
        reason: 'the resume did not land: ${rig.trail}',
      );
      expect(rig.seedsSent(), <String>[
        seed,
      ], reason: 'the phone must not send a second seed: ${rig.trail}');
      _expectVerdict(
        rig.check(seeds: <int, String>{0: _derived(0), 2: _derived(2)}),
        'own_seed',
        'seed acknowledged only by a room snapshot after resume, game '
            'carries the derived seed',
        rig,
      );
    });

    testWidgets('acknowledged, re-seated by set_players, own seed kept, is '
        'fair', (WidgetTester tester) async {
      // Section 15: the seat token stays, the number moves, and the seed
      // moves with the player. This phone joins as seat 1 of four and the
      // host shrinks the room to two, which puts it at seat 2.
      final _Rig rig = _Rig(tester);
      final Future<void> joined = rig.controller.joinRoom(
        code: 'K7M2QP',
        name: 'Sam',
      );
      await rig.settle();
      final String joinId = rig.sent().single['id']! as String;
      rig.push('seat_assigned', <String, Object?>{
        'seat': 1,
        'seat_token': 'tok-guest',
      });
      rig.push(
        'room',
        _roomJson(
          seq: 4,
          players: 4,
          seats: <Map<String, Object?>>[
            _seatJson(0, seed: _hostSeed, origin: 'player'),
            _seatJson(1),
          ],
        ),
        re: joinId,
      );
      await rig.settle();
      await joined;
      expect(rig.seedsSent(), hasLength(1), reason: rig.trail);
      final String seed = rig.seedsSent().single;
      rig.ackSeed(1, seed);
      await rig.settle();
      expect(rig.controller.seat, 1, reason: rig.trail);
      rig.push('seat_assigned', <String, Object?>{
        'seat': 2,
        'seat_token': 'tok-guest',
      });
      rig.push(
        'room',
        _roomJson(
          seq: 6,
          seats: <Map<String, Object?>>[
            _seatJson(0, seed: _hostSeed, origin: 'player'),
            _seatJson(2, seed: seed, origin: 'player'),
          ],
        ),
      );
      await rig.settle();
      expect(
        rig.controller.seat,
        2,
        reason: 'the re-seat was not taken: ${rig.trail}',
      );
      expect(rig.seedsSent(), <String>[seed], reason: rig.trail);
      _expectVerdict(
        rig.check(seeds: <int, String>{0: _hostSeed, 2: seed}),
        null,
        'seed acknowledged at seat 1, re-seated to seat 2, game carries it',
        rig,
      );
    });

    testWidgets('a rematch does not inherit the acknowledgement', (
      WidgetTester tester,
    ) async {
      final _Rig rig = _Rig(tester);
      final String first = await rig.openComputerRoom();
      rig.ackSeed(0, first);
      await rig.settle();
      expect(
        rig.controller.room!.seats.first.seedOrigin,
        SeedOrigin.player,
        reason: 'chain 0 was not acknowledged: ${rig.trail}',
      );
      // Section 16.2: a new chain, every seed cleared, back in LOBBY.
      rig.push(
        'room',
        _roomJson(
          seq: rig.controller.room!.seq + 1,
          chainIndex: 1,
          commit: _chain2.commit,
          seats: <Map<String, Object?>>[_seatJson(0), _seatJson(2, bot: true)],
        ),
      );
      await rig.settle();
      expect(rig.controller.room!.chainIndex, 1, reason: rig.trail);
      expect(
        rig.seedsSent(),
        hasLength(2),
        reason: 'the rematch lobby must get a seed of its own: ${rig.trail}',
      );
      expect(rig.seedsSent().last, isNot(first), reason: rig.trail);
      _expectVerdict(
        rig.check(
          chain: _chain2,
          seeds: <int, String>{
            0: seatSeedForChain(_chain2.commit, 0),
            2: seatSeedForChain(_chain2.commit, 2),
          },
        ),
        null,
        'chain 0 acknowledged, rematch chain 1 not acknowledged, game '
        'carries the derived seed',
        rig,
      );
    });
  });
}
