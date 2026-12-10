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

List<Frame> _game({String? gameId, required Map<int, String> seeds}) {
  final String id = gameId ?? gameIdForChain(_commit);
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
        'reveal': _chain.reveal(k),
        'value': drawDie(_chain.reveal(k), id, joined, k, 0),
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
}
