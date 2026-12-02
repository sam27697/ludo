// C-731t: every phone that holds a seat in a LOBBY sends its own seed
// (order 731, docs/PROTOCOL.md sections 11.2 and 16.5).
//
// Written from the order's contract and the protocol, not from the client's
// code. A real RoomController runs over a FakeTransport; the test plays the
// server by hand, frame by frame, so every send is observable and every answer
// is chosen by the test. The server side follows packages/ludo_server
// connection.dart `_handleSetSeed`: success is a `seat_seed` frame with `re`
// set to the request id and the room's next `seq`; failure is an `error` frame
// with `re` and a code.
//
// Missing until order 731's lib lands, so this file does not compile on a tree
// without it, by design: `package:ludo_client/src/net/client_seed.dart`
// (`newClientSeed`) and `RoomController.seedRefusal`.
//
// Nothing here is random and nothing waits on a clock: every wait is a drain
// of the event queue. Every failure names the scenario, the frames the client
// sent, and the command that replays it.
//
// Replay: flutter test test/c731_client_seed_test.dart --plain-name '<id>'

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' hide testWidgets;
import 'package:flutter_test/flutter_test.dart' as ft show testWidgets;
import 'package:ludo_client/src/net/client_seed.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://c731-client-seed.invalid/ws';
const String _code = 'K7M2QP';
const String _linkId = 't5k2q9a-x7m3pd';
final RegExp _seedShape = RegExp(r'^[A-Za-z0-9_-]{32}$');

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'c731-srv-${_serverIdSeq.toString().padLeft(6, '0')}';
}

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;
String _idOf(String sentText) => _decode(sentText)['id']! as String;
String _typeOf(String sentText) => _decode(sentText)['t']! as String;

String _frame({
  required String type,
  String? re,
  Map<String, Object?> data = const <String, Object?>{},
}) => jsonEncode(<String, Object?>{
  'v': 1,
  't': type,
  'id': _nextServerId(),
  're': ?re,
  'd': data,
});

/// 64 hex characters that differ for every chain index.
String _chainCommit(int index) => index.toRadixString(16).padLeft(2, '0') * 32;

/// A seed the test hands out as the OTHER seat's seed.
const String _otherSeed = 'other-seat-seed-0123456789abcdef';

/// Controllers made by a scenario in the running test. Each is disposed
/// inside the test body, so the 10 s request timer of a request nobody
/// answered is not left pending when the framework checks its invariants.
final List<RoomController> _owned = <RoomController>[];

void scenario(
  String description,
  Future<void> Function(WidgetTester tester) body,
) {
  ft.testWidgets(description, (WidgetTester tester) async {
    _owned.clear();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    try {
      await body(tester);
    } finally {
      for (final RoomController controller in _owned) {
        controller.dispose();
      }
      _owned.clear();
      await tester.pump(const Duration(seconds: 11));
    }
  });
}

class _Connector {
  final List<FakeTransport> _queue = <FakeTransport>[];
  void enqueue(FakeTransport transport) => _queue.add(transport);
  Future<WireTransport> call(Uri url) async {
    if (_queue.isEmpty) {
      throw StateError('_Connector: nothing queued for $url');
    }
    return _queue.removeAt(0);
  }
}

/// One incoming frame as the client saw it, with the number of frames the
/// client had sent when it arrived. A `set_seed` at sent index `i` was sent
/// after this frame exactly when `i >= sentBefore`.
class _Incoming {
  _Incoming(this.type, this.sentBefore, this.chainIndex, this.hasCommit);
  final String type;
  final int sentBefore;
  final int? chainIndex;
  final bool hasCommit;
}

class _Sent {
  _Sent(this.index, this.id, this.seed);
  final int index;
  final String id;
  final String seed;
}

/// The scenario: a controller, its transport, and the server's view of the
/// room (seq, chain, which seat holds which seed).
class _S {
  _S(this.id, this.tester, this.controller, this.transport);

  final String id;
  final WidgetTester tester;
  final RoomController controller;
  final FakeTransport transport;

  final List<_Incoming> incoming = <_Incoming>[];
  final Set<String> _answered = <String>{};

  int me = 0;
  int seq = 1;
  int chain = 0;
  String state = 'LOBBY';
  final Map<int, String?> seeds = <int, String?>{0: null, 1: null};

  static _S open(WidgetTester tester, String id) {
    final _Connector connector = _Connector();
    final FakeTransport transport = FakeTransport();
    connector.enqueue(transport);
    final RoomController controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: connector.call,
    );
    _owned.add(controller);
    return _S(id, tester, controller, transport);
  }

  String get why =>
      '$id: client sent ${transport.sentRaw.map(_typeOf).toList()}, '
      'phase=${controller.phase}, seedRefusal=${controller.seedRefusal}. '
      'Fixed frames, nothing random. reproduce: flutter test '
      "test/c731_client_seed_test.dart --plain-name '$id'";

  Future<void> settle() async {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
  }

  Map<String, Object?> roomJson({
    String? stateOverride,
    Map<int, String?>? seedsOverride,
    int? chainOverride,
    int? seqOverride,
  }) {
    final String st = stateOverride ?? state;
    final Map<int, String?> held = seedsOverride ?? seeds;
    final int ci = chainOverride ?? chain;
    final bool started = st == 'PLAYING' || st == 'FINISHED';
    return <String, Object?>{
      'code': _code,
      'state': st,
      'host_seat': 0,
      'players': 2,
      'rules': <String, Object?>{
        'blocks': true,
        'capture_bonus': true,
        'turn_seconds': 45,
      },
      'chain_commit': _chainCommit(ci),
      'chain_index': ci,
      'game_id': started ? '00000000000000a$ci' : null,
      'client_seeds': started ? '0:s0|1:s1' : null,
      'seats': <Map<String, Object?>>[
        for (final MapEntry<int, String?> e in held.entries)
          <String, Object?>{
            'seat': e.key,
            'name': e.key == 0 ? 'Sam' : 'Bob',
            'connected': true,
            'tokens': const <int>[-1, -1, -1, -1],
            'client_seed': e.value,
            'seed_origin': e.value == null ? null : 'player',
          },
      ],
      'turn': null,
      'winner': st == 'FINISHED' ? 0 : null,
      'seq': seqOverride ?? seq,
    };
  }

  /// Delivers one server frame and records what the client had sent so far.
  Future<void> deliver(
    String type,
    Map<String, Object?> data, {
    String? re,
  }) async {
    final Object? commit = data['chain_commit'];
    final Object? idx = data['chain_index'];
    incoming.add(
      _Incoming(
        type,
        transport.sentRaw.length,
        idx is int ? idx : null,
        commit is String,
      ),
    );
    transport.pushText(_frame(type: type, re: re, data: data));
    await settle();
  }

  /// A broadcast that carries seq: the server's seq moves by one.
  Future<void> pushSeq(String type, Map<String, Object?> data) {
    seq += 1;
    return deliver(type, <String, Object?>{...data, 'seq': seq});
  }

  /// A `room` push at the next seq, built from the server's current view.
  Future<void> pushRoom({
    String? stateOverride,
    Map<int, String?>? seedsOverride,
  }) async {
    seq += 1;
    await deliver(
      'room',
      roomJson(stateOverride: stateOverride, seedsOverride: seedsOverride),
    );
  }

  Future<void> seatAssigned(int seat) {
    me = seat;
    return deliver('seat_assigned', <String, Object?>{
      'seat': seat,
      'seat_token': 'tok-c731-$seat',
    });
  }

  String get lastSentId => _idOf(transport.sentRaw.last);

  /// Host path: createRoom answered by seat 0 and the LOBBY room.
  Future<void> hostCreates() async {
    unawaited(controller.createRoom(name: 'Sam', players: 2));
    await settle();
    await seatAssigned(0);
    seeds[1] = null;
    await deliver('room', roomJson(), re: lastSentId);
  }

  Future<void> joinsByCode() async {
    unawaited(controller.joinRoom(code: _code, name: 'Bob'));
    await settle();
    final String req = lastSentId;
    await seatAssigned(1);
    await deliver('room', roomJson(), re: req);
  }

  Future<void> joinsByLink() async {
    unawaited(controller.joinByLink(link: _linkId, name: 'Bob'));
    await settle();
    final String req = lastSentId;
    await seatAssigned(1);
    await deliver('room', roomJson(), re: req);
  }

  /// A resume answered by [room].
  Future<void> resumes({
    required int seat,
    required Map<String, Object?> room,
  }) async {
    me = seat;
    unawaited(
      controller.resumeRoom(
        code: _code,
        seat: seat,
        seatToken: 'tok-c731-$seat',
      ),
    );
    await settle();
    await deliver('room', room, re: lastSentId);
  }

  List<String> sentOf(String type) =>
      transport.sentRaw.where((String raw) => _typeOf(raw) == type).toList();

  List<_Sent> get setSeeds => <_Sent>[
    for (int i = 0; i < transport.sentRaw.length; i += 1)
      if (_typeOf(transport.sentRaw[i]) == 'set_seed')
        _Sent(
          i,
          _idOf(transport.sentRaw[i]),
          (_decode(transport.sentRaw[i])['d']!
                  as Map<String, Object?>)['client_seed']
              as String,
        ),
  ];

  void expectSetSeedCount(int count, String when) {
    expect(
      setSeeds,
      hasLength(count),
      reason:
          'expected $count set_seed frames $when; saw ${setSeeds.length}. $why',
    );
  }

  /// The server answers every `set_seed` it has not answered yet. With
  /// [errorCode] null it is the success path of connection.dart: `seat_seed`
  /// with `re` and the room's next seq.
  Future<void> answerSeeds({String? errorCode}) async {
    for (final _Sent s in setSeeds) {
      if (!_answered.add(s.id)) {
        continue;
      }
      if (errorCode != null) {
        await deliver('error', <String, Object?>{
          'code': errorCode,
          'message': 'c731 refused',
        }, re: s.id);
        continue;
      }
      seeds[me] = s.seed;
      seq += 1;
      await deliver('seat_seed', <String, Object?>{
        'seat': me,
        'client_seed': s.seed,
        'origin': 'player',
        'seq': seq,
      }, re: s.id);
    }
  }

  SeatState get ownSeat =>
      controller.room!.seats.firstWhere((SeatState x) => x.seat == me);

  void expectNoResync(String when) {
    expect(
      sentOf('resume'),
      isEmpty,
      reason: 'expected no resume (resync) request $when. $why',
    );
    expect(
      controller.hasDesynced,
      isFalse,
      reason: 'expected hasDesynced false $when. $why',
    );
  }

  /// Case 12. [chains] names, in order, the chain index each outgoing
  /// `set_seed` belongs to. Each must have gone out after the first incoming
  /// frame that carried the `chain_commit` of that chain.
  void expectOrdering(List<int> chains) {
    final List<_Sent> sent = setSeeds;
    expect(
      sent,
      hasLength(chains.length),
      reason:
          'ordering check expected ${chains.length} set_seed frames; saw '
          '${sent.length}. $why',
    );
    for (int k = 0; k < sent.length; k += 1) {
      final int chainIndex = chains[k];
      final Iterable<_Incoming> commits = incoming.where(
        (_Incoming f) => f.hasCommit && f.chainIndex == chainIndex,
      );
      expect(
        commits,
        isNotEmpty,
        reason:
            'no incoming frame carried chain_commit for chain $chainIndex, '
            'yet set_seed #$k was sent. $why',
      );
      final _Incoming first = commits.first;
      expect(
        sent[k].index,
        greaterThanOrEqualTo(first.sentBefore),
        reason:
            'set_seed #$k (chain $chainIndex) was sent as frame '
            '${sent[k].index}, before the first frame with its chain_commit '
            '(a ${first.type} that arrived after ${first.sentBefore} client '
            'frames). PROTOCOL 11.2 and 16.5: the commit comes first. $why',
      );
    }
  }
}

void main() {
  scenario('731.1 host createRoom sends exactly one set_seed, after the create '
      'reply, with a 32 character seed', (WidgetTester tester) async {
    final _S s = _S.open(tester, '731.1 host createRoom');
    unawaited(s.controller.createRoom(name: 'Sam', players: 2));
    await s.settle();
    s.expectSetSeedCount(0, 'before the create reply arrived');
    await s.seatAssigned(0);
    s.expectSetSeedCount(0, 'after seat_assigned but before the room reply');
    await s.deliver('room', s.roomJson(), re: s.lastSentId);
    s.expectSetSeedCount(1, 'after the create reply');
    final List<String> types = s.transport.sentRaw.map(_typeOf).toList();
    expect(
      types.indexOf('set_seed'),
      greaterThan(types.indexOf('create_room')),
      reason: 'set_seed must follow create_room. ${s.why}',
    );
    final String seed = s.setSeeds.single.seed;
    expect(
      _seedShape.hasMatch(seed),
      isTrue,
      reason:
          'expected a seed matching ${_seedShape.pattern}; saw "$seed". ${s.why}',
    );
    await s.settle();
    s.expectSetSeedCount(1, 'after the loop went idle');
    s.expectOrdering(<int>[0]);
  });

  scenario(
    '731.2 the seat_seed answer lands: own seed, origin player, seq + 1, '
    'no resync',
    (WidgetTester tester) async {
      final _S s = _S.open(tester, '731.2 answer lands');
      await s.hostCreates();
      final int seqBefore = s.controller.room!.seq;
      expect(
        s.ownSeat.clientSeed,
        isNull,
        reason: 'fixture: the seed is not set before the answer. ${s.why}',
      );
      s.expectSetSeedCount(1, 'before the answer');
      final String sent = s.setSeeds.single.seed;
      await s.answerSeeds();
      expect(
        s.ownSeat.clientSeed,
        sent,
        reason:
            'expected own seat clientSeed == the seed sent ($sent); saw '
            '${s.ownSeat.clientSeed}. ${s.why}',
      );
      expect(
        s.ownSeat.seedOrigin,
        SeedOrigin.player,
        reason:
            'expected SeedOrigin.player; saw ${s.ownSeat.seedOrigin}. ${s.why}',
      );
      expect(
        s.controller.room!.seq,
        seqBefore + 1,
        reason:
            'expected room.seq $seqBefore + 1 (reduced once, not twice); '
            'saw ${s.controller.room!.seq}. ${s.why}',
      );
      s.expectNoResync('after the seat_seed answer');
      expect(
        s.controller.phase,
        RoomPhase.connected,
        reason: 'expected phase connected after the answer. ${s.why}',
      );
      s.expectSetSeedCount(1, 'after the answer');
      s.expectOrdering(<int>[0]);
    },
  );

  scenario('731.3 joinRoom by typed code sends exactly one set_seed', (
    WidgetTester tester,
  ) async {
    final _S s = _S.open(tester, '731.3 joinRoom by code');
    unawaited(s.controller.joinRoom(code: _code, name: 'Bob'));
    await s.settle();
    s.expectSetSeedCount(0, 'before the join reply');
    final String req = s.lastSentId;
    await s.seatAssigned(1);
    await s.deliver('room', s.roomJson(), re: req);
    s.expectSetSeedCount(1, 'after the join reply');
    expect(
      _seedShape.hasMatch(s.setSeeds.single.seed),
      isTrue,
      reason: 'seed shape. ${s.why}',
    );
    await s.answerSeeds();
    s.expectSetSeedCount(1, 'after the answer');
    s.expectOrdering(<int>[0]);
  });

  scenario('731.4 joinByLink sends exactly one set_seed', (
    WidgetTester tester,
  ) async {
    final _S s = _S.open(tester, '731.4 joinByLink');
    await s.joinsByLink();
    s.expectSetSeedCount(1, 'after the link join reply');
    await s.answerSeeds();
    s.expectSetSeedCount(1, 'after the answer');
    s.expectOrdering(<int>[0]);
  });

  scenario('731.5 a knock holds no seat: zero while pending, one once '
      'accepted', (WidgetTester tester) async {
    final _S s = _S.open(tester, '731.5 knock');
    unawaited(s.controller.joinRoom(code: _code, name: 'Bob'));
    await s.settle();
    await s.deliver('knock_pending', <String, Object?>{
      'knock_id': 'kn-0001',
      'expires_ms': 60000,
    }, re: s.lastSentId);
    expect(
      s.controller.knockState.phase,
      KnockPhase.pending,
      reason: 'fixture: knock pending. ${s.why}',
    );
    s.expectSetSeedCount(0, 'while the knock is pending');
    await s.settle();
    s.expectSetSeedCount(0, 'after the loop went idle with the knock pending');
    s.me = 1;
    await s.seatAssigned(1);
    s.expectSetSeedCount(0, 'after seat_assigned, before the room');
    s.seq = 20;
    await s.deliver('room', s.roomJson());
    expect(
      s.controller.knockState.phase,
      KnockPhase.accepted,
      reason: 'fixture: knock accepted. ${s.why}',
    );
    s.expectSetSeedCount(1, 'after the accepting room');
    await s.answerSeeds();
    s.expectSetSeedCount(1, 'after the answer');
    s.expectOrdering(<int>[0]);
  });

  scenario('731.6a resume into a LOBBY whose own seat has no seed sends one', (
    WidgetTester tester,
  ) async {
    final _S s = _S.open(tester, '731.6a resume lobby null seed');
    s.seq = 7;
    await s.resumes(seat: 1, room: s.roomJson());
    s.expectSetSeedCount(1, 'after a resume into a LOBBY with a null own seed');
    await s.answerSeeds();
    s.expectSetSeedCount(1, 'after the answer');
    s.expectOrdering(<int>[0]);
  });

  scenario('731.6b resume into a LOBBY whose own seat already has a seed sends '
      'none', (WidgetTester tester) async {
    final _S s = _S.open(tester, '731.6b resume lobby seeded');
    s.seq = 7;
    s.seeds[1] = 'already-chosen-seed-0123456789ab';
    await s.resumes(seat: 1, room: s.roomJson());
    s.expectSetSeedCount(0, 'after a resume into a LOBBY with an own seed');
    await s.pushRoom();
    s.expectSetSeedCount(0, 'after a later room frame, same chain');
  });

  scenario('731.6c resume into PLAYING sends none', (
    WidgetTester tester,
  ) async {
    final _S s = _S.open(tester, '731.6c resume playing');
    s.seq = 7;
    s.state = 'PLAYING';
    await s.resumes(seat: 1, room: s.roomJson());
    s.expectSetSeedCount(0, 'after a resume into PLAYING');
    await s.pushRoom();
    s.expectSetSeedCount(0, 'after a later PLAYING room frame');
  });

  scenario('731.6d resume into FINISHED sends none', (
    WidgetTester tester,
  ) async {
    final _S s = _S.open(tester, '731.6d resume finished');
    s.seq = 7;
    s.state = 'FINISHED';
    await s.resumes(seat: 1, room: s.roomJson());
    s.expectSetSeedCount(0, 'after a resume into FINISHED');
    await s.pushRoom();
    s.expectSetSeedCount(0, 'after a later FINISHED room frame');
  });

  scenario('731.6e resume into a LOBBY that does not list the phone seat sends '
      'none', (WidgetTester tester) async {
    final _S s = _S.open(tester, '731.6e resume seat absent from snapshot');
    s.seq = 7;
    await s.resumes(seat: 3, room: s.roomJson());
    s.expectSetSeedCount(0, 'when the held seat 3 is not in room.seats');
    await s.pushRoom();
    s.expectSetSeedCount(0, 'after a later room frame without that seat');
  });

  scenario('731.7 one send per chain on one connection however many frames '
      'arrive', (WidgetTester tester) async {
    final _S s = _S.open(tester, '731.7 never twice');
    await s.hostCreates();
    s.expectSetSeedCount(1, 'after create');
    await s.answerSeeds();
    s.expectSetSeedCount(1, 'after the answer');

    await s.pushSeq('player_joined', <String, Object?>{
      'seat': 2,
      'name': 'Cy',
    });
    s.expectSetSeedCount(1, 'after player_joined');
    await s.pushSeq('presence', <String, Object?>{
      'seat': 1,
      'connected': false,
    });
    await s.pushSeq('presence', <String, Object?>{
      'seat': 1,
      'connected': true,
    });
    s.expectSetSeedCount(1, 'after presence frames');
    await s.pushSeq('seat_seed', <String, Object?>{
      'seat': 1,
      'client_seed': _otherSeed,
      'origin': 'player',
    });
    s.seeds[1] = _otherSeed;
    s.expectSetSeedCount(1, 'after another seat seed arrived');

    // The room repeated for the same chain, once with the own seed visible
    // and twice showing it null again (a stale or reshaped snapshot).
    await s.pushRoom();
    s.expectSetSeedCount(1, 'after a repeated room, own seed shown');
    await s.pushRoom(seedsOverride: <int, String?>{0: null, 1: _otherSeed});
    await s.pushRoom(seedsOverride: <int, String?>{0: null, 1: null});
    s.expectSetSeedCount(
      1,
      'after repeated room frames with the own seed null again',
    );
    s.expectNoResync('during the whole frame storm');
    s.expectOrdering(<int>[0]);
  });

  scenario('731.7b an unanswered set_seed is not resent on later frames', (
    WidgetTester tester,
  ) async {
    final _S s = _S.open(tester, '731.7b unanswered');
    await s.hostCreates();
    s.expectSetSeedCount(1, 'after create');
    await s.pushSeq('player_joined', <String, Object?>{
      'seat': 1,
      'name': 'Bob',
    });
    await s.pushRoom();
    await s.pushSeq('presence', <String, Object?>{
      'seat': 1,
      'connected': true,
    });
    s.expectSetSeedCount(1, 'with the first set_seed still unanswered');
  });

  scenario(
    '731.8 rematch LOBBY with the next chain_index sends one fresh seed',
    (WidgetTester tester) async {
      final _S s = _S.open(tester, '731.8 rematch chain');
      await s.hostCreates();
      await s.answerSeeds();
      final String first = s.setSeeds.single.seed;
      s.seeds[1] = _otherSeed;
      await s.pushRoom(stateOverride: 'PLAYING');
      s.expectSetSeedCount(1, 'while PLAYING');
      await s.pushRoom(stateOverride: 'FINISHED');
      s.expectSetSeedCount(1, 'while FINISHED');

      s.chain = 1;
      s.seeds[0] = null;
      s.seeds[1] = null;
      await s.pushRoom(stateOverride: 'LOBBY');
      s.expectSetSeedCount(2, 'after the rematch LOBBY with chain_index 1');
      final String second = s.setSeeds.last.seed;
      expect(
        _seedShape.hasMatch(second),
        isTrue,
        reason: 'second seed shape; saw "$second". ${s.why}',
      );
      expect(
        second,
        isNot(first),
        reason: 'the rematch seed must be new; both were "$first". ${s.why}',
      );
      await s.answerSeeds();
      expect(
        s.ownSeat.clientSeed,
        second,
        reason: 'own seat holds the second seed after its answer. ${s.why}',
      );
      await s.pushRoom();
      s.expectSetSeedCount(2, 'after a repeated room of chain 1');
      s.expectNoResync('across the rematch');
      s.expectOrdering(<int>[0, 1]);
    },
  );

  scenario('731.8b a rematch LOBBY that answers the phone own rematch request '
      'sends one fresh seed', (WidgetTester tester) async {
    final _S s = _S.open(tester, '731.8b rematch via own request');
    await s.hostCreates();
    await s.answerSeeds();
    s.seeds[1] = _otherSeed;
    await s.pushRoom(stateOverride: 'PLAYING');
    await s.pushRoom(stateOverride: 'FINISHED');
    s.expectSetSeedCount(1, 'while FINISHED');

    unawaited(s.controller.rematch());
    await s.settle();
    final String req = s.lastSentId;
    expect(
      _typeOf(s.transport.sentRaw.last),
      'rematch',
      reason: 'fixture: the phone sent rematch. ${s.why}',
    );
    s.chain = 1;
    s.seeds[0] = null;
    s.seeds[1] = null;
    s.seq += 1;
    await s.deliver('room', <String, Object?>{
      ...s.roomJson(stateOverride: 'LOBBY'),
      'rematch': <String, Object?>{
        'by': 0,
        'ready': <int>[0],
      },
    }, re: req);
    s.expectSetSeedCount(2, 'after the rematch LOBBY answered the request');
    s.expectOrdering(<int>[0, 1]);
  });

  for (final String code in <String>[
    'WRONG_PHASE',
    'SEED_ALREADY_SET',
    'NO_SUCH_ROOM',
    'BAD_FIELD',
    'BAD_SEAT_TOKEN',
    'SOMETHING_NEW',
  ]) {
    scenario('731.9 refusal $code leaves phase, error fields and room alone, '
        'keeps the code, never retries', (WidgetTester tester) async {
      final _S s = _S.open(tester, '731.9 refusal $code');
      await s.hostCreates();
      s.expectSetSeedCount(1, 'after create');
      final RoomPhase phase = s.controller.phase;
      final String? errCode = s.controller.errorCode;
      final String? errMsg = s.controller.errorMessage;
      final RoomState roomState = s.controller.room!.state;
      final int roomSeq = s.controller.room!.seq;
      final String roomCode = s.controller.room!.code;
      final int chainIndex = s.controller.room!.chainIndex;
      final List<String?> seedsBefore = <String?>[
        for (final SeatState x in s.controller.room!.seats) x.clientSeed,
      ];

      await s.answerSeeds(errorCode: code);

      expect(
        s.controller.seedRefusal,
        code,
        reason:
            'expected seedRefusal "$code"; saw ${s.controller.seedRefusal}. ${s.why}',
      );
      expect(
        s.controller.phase,
        phase,
        reason:
            'expected phase $phase unchanged; saw ${s.controller.phase}. ${s.why}',
      );
      expect(
        s.controller.errorCode,
        errCode,
        reason:
            'expected errorCode $errCode unchanged; saw '
            '${s.controller.errorCode}. ${s.why}',
      );
      expect(
        s.controller.errorMessage,
        errMsg,
        reason:
            'expected errorMessage $errMsg unchanged; saw '
            '${s.controller.errorMessage}. ${s.why}',
      );
      final RoomSnapshot? room = s.controller.room;
      expect(room, isNotNull, reason: 'the room must be kept. ${s.why}');
      expect(room!.state, roomState, reason: 'room state changed. ${s.why}');
      expect(room.seq, roomSeq, reason: 'room seq changed. ${s.why}');
      expect(room.code, roomCode, reason: 'room code changed. ${s.why}');
      expect(room.chainIndex, chainIndex, reason: 'chain changed. ${s.why}');
      expect(
        <String?>[for (final SeatState x in room.seats) x.clientSeed],
        seedsBefore,
        reason: 'a refused seed must not appear on any seat. ${s.why}',
      );
      s.expectNoResync('after the refusal');

      // Later frames on the same connection and chain: no second attempt.
      await s.pushRoom();
      await s.pushSeq('player_joined', <String, Object?>{
        'seat': 2,
        'name': 'Cy',
      });
      await s.pushSeq('presence', <String, Object?>{
        'seat': 1,
        'connected': true,
      });
      await s.pushRoom();
      s.expectSetSeedCount(1, 'after a refusal and later frames on one chain');
      expect(
        s.controller.seedRefusal,
        code,
        reason: 'the refusal code stays readable. ${s.why}',
      );
      s.expectOrdering(<int>[0]);
    });
  }

  scenario(
    '731.10 seedRefusal is null before any refusal and after a success',
    (WidgetTester tester) async {
      final _S s = _S.open(tester, '731.10 seedRefusal null');
      expect(
        s.controller.seedRefusal,
        isNull,
        reason: 'expected null on a fresh controller. ${s.why}',
      );
      await s.hostCreates();
      expect(
        s.controller.seedRefusal,
        isNull,
        reason: 'expected null with the set_seed sent and unanswered. ${s.why}',
      );
      await s.answerSeeds();
      expect(
        s.controller.seedRefusal,
        isNull,
        reason: 'expected null after a successful answer. ${s.why}',
      );
      await s.pushRoom();
      expect(
        s.controller.seedRefusal,
        isNull,
        reason: 'expected null after later frames. ${s.why}',
      );
    },
  );

  test('731.11 newClientSeed: 200 calls all match the shape and all differ', () {
    final List<String> seen = <String>[];
    for (int i = 0; i < 200; i += 1) {
      final String seed = newClientSeed();
      expect(
        _seedShape.hasMatch(seed),
        isTrue,
        reason:
            'call #$i returned "$seed" (length ${seed.length}); expected '
            '${_seedShape.pattern}. The generator draws from Random.secure(), so '
            'there is no seed to replay: the failing value above is the report.',
      );
      seen.add(seed);
    }
    expect(
      seen.toSet().length,
      200,
      reason:
          'expected 200 distinct seeds from 200 calls; saw '
          '${seen.toSet().length} distinct. Generator is not random enough.',
    );
  });

  scenario('731.12 ordering: every set_seed follows the chain_commit of its '
      'chain, on each way in', (WidgetTester tester) async {
    // create
    final _S a = _S.open(tester, '731.12a create');
    await a.hostCreates();
    a.expectOrdering(<int>[0]);
    // link join
    final _S b = _S.open(tester, '731.12b link');
    await b.joinsByLink();
    b.expectOrdering(<int>[0]);
    // code join
    final _S c = _S.open(tester, '731.12c code');
    await c.joinsByCode();
    c.expectOrdering(<int>[0]);
    // resume
    final _S d = _S.open(tester, '731.12d resume');
    d.seq = 5;
    await d.resumes(seat: 1, room: d.roomJson());
    d.expectOrdering(<int>[0]);
    // rematch
    final _S e = _S.open(tester, '731.12e rematch');
    await e.hostCreates();
    await e.answerSeeds();
    await e.pushRoom(stateOverride: 'PLAYING');
    await e.pushRoom(stateOverride: 'FINISHED');
    e.chain = 1;
    e.seeds[0] = null;
    e.seeds[1] = null;
    await e.pushRoom(stateOverride: 'LOBBY');
    e.expectOrdering(<int>[0, 1]);
  });
}
