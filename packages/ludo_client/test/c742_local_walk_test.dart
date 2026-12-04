// Tests for work/ludo/orders/742-local-walk-on-tap.md, L1-L9: the mover's walk
// starts on the tap, from server truth already on the phone, and never
// invents an outcome. Written from the order's text; nothing below is read
// off the implementation.
//
// GameScreen is mounted over a real RoomController on a FakeTransport, the way
// test/play_tap_ack_test.dart and test/step_tick_travel_test.dart do it, with
// a recording FeedbackService. The helpers below are copied by hand from those
// files (the project's rule is never to import across test files).
//
// Time is the widget tester's fake clock: every wait is a pump with an
// explicit duration (one kTokenStepDuration per square), never pumpAndSettle,
// because a legal ring or the turn countdown is live for most of these rooms.
//
// Where a drawn token is read: Key('token-S-T') centre against the centre of
// the square of a given progress, scaled to the board's measured size, the
// same arithmetic test/token_travel_test.dart uses.
//
// Every move sent here is answered (a `moved` reply or a rejected-intention
// error) before the test ends, so no request timeout is left pending.
//
// Fixtures: seat 0 is me. Seat 1 is the opponent. Room seq starts at 1; every
// pushed frame that counts takes the next one.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/board.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://c742-local-walk-test.invalid/ws';

Key _hitKey(int seat, int index) => Key('board-token-hit-$seat-$index');
Key _liftKey(int seat, int index) => Key('board-token-lifted-$seat-$index');

// --- frames ---------------------------------------------------------------

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'c742-walk-srv-id-${_serverIdSeq.toString().padLeft(6, '0')}';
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

Map<String, Object?> _seatJson(
  int seat, {
  String name = '',
  List<int> tokens = const <int>[-1, -1, -1, -1],
}) => <String, Object?>{
  'seat': seat,
  'name': name,
  'connected': true,
  'tokens': tokens,
  'client_seed': null,
  'seed_origin': null,
};

Map<String, Object?> _turnJson({
  required int seat,
  required String phase,
  required int k,
  int? value,
  List<int>? legal,
  List<int>? queue,
  List<Map<String, Object?>>? legalByFace,
}) => <String, Object?>{
  'seat': seat,
  'phase': phase,
  'deadline_ms': 45000,
  'k': k,
  'value': ?value,
  'legal': ?legal,
  'queue': ?queue,
  'legal_by_face': ?legalByFace,
};

Map<String, Object?> _roomJson({
  required List<Map<String, Object?>> seats,
  required Map<String, Object?> turn,
}) => <String, Object?>{
  'code': 'K7M2QP',
  'state': 'PLAYING',
  'host_seat': 0,
  'players': 2,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': seats,
  'turn': turn,
  'winner': null,
  'seq': 1,
};

class _Connector {
  final List<FakeTransport> _queue = <FakeTransport>[];

  void enqueue(FakeTransport transport) => _queue.add(transport);

  Future<WireTransport> call(Uri url) async {
    if (_queue.isEmpty) {
      throw StateError(
        '_Connector: connect() has no transport queued for $url',
      );
    }
    return _queue.removeAt(0);
  }
}

class _FakeFeedbackService implements FeedbackService {
  final List<FeedbackCue> recorded = <FeedbackCue>[];

  @override
  void play(FeedbackCue cue) {
    recorded.add(cue);
  }

  int count(FeedbackCue cue) =>
      recorded.where((FeedbackCue c) => c == cue).length;
}

Widget _harness(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    locale: const Locale('en'),
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: (BuildContext context, Widget? child) {
      final MediaQueryData data = MediaQuery.of(context);
      return MediaQuery(
        data: data.copyWith(disableAnimations: disableAnimations),
        child: child!,
      );
    },
    home: child,
  );
}

// --- the rig --------------------------------------------------------------

/// One mounted room: me on seat 0, a controller, its transport, the recording
/// feedback service, and the running server seq.
class _Rig {
  _Rig(this.tester, this.controller, this.transport, this.fake);

  final WidgetTester tester;
  final RoomController controller;
  final FakeTransport transport;
  final _FakeFeedbackService fake;
  int seq = 1;
  String scenario = '';

  int get steps => fake.count(FeedbackCue.step);

  List<String> movesSince(int sentBefore) => transport.sentRaw
      .skip(sentBefore)
      .where((String s) => _typeOf(s) == 'move')
      .toList();

  /// Taps my token [index], one frame later. Returns the `move` frame text.
  Future<String> tap(int index) async {
    final int before = transport.sentRaw.length;
    await tester.tap(find.byKey(_hitKey(0, index)));
    await tester.pump();
    final List<String> moves = movesSince(before);
    expect(
      moves,
      hasLength(1),
      reason:
          'fixture: a tap on my legal token $index must put exactly one move '
          'on the wire, got ${moves.length} ($scenario)',
    );
    return moves.single;
  }

  Future<void> flush() async {
    await tester.pump();
    await tester.pump();
  }

  /// Answers [moveText] with a `moved` reply (re = its id), the next seq.
  Future<void> pushMoved(
    String moveText, {
    required int seat,
    required int token,
    required int from,
    required int to,
    List<(int, int)> captured = const <(int, int)>[],
  }) async {
    seq += 1;
    transport.pushText(
      _frame(
        type: 'moved',
        re: _idOf(moveText),
        data: <String, Object?>{
          'seat': seat,
          'token': token,
          'from': from,
          'to': to,
          'captured': <Map<String, Object?>>[
            for (final (int s, int t) in captured)
              <String, Object?>{'seat': s, 'token': t},
          ],
          'extra_roll': false,
          'seq': seq,
        },
      ),
    );
    await flush();
  }

  /// A broadcast `moved` with no request behind it (another seat's move).
  Future<void> pushOtherMoved({
    required int seat,
    required int token,
    required int from,
    required int to,
  }) async {
    seq += 1;
    transport.pushText(
      _frame(
        type: 'moved',
        data: <String, Object?>{
          'seat': seat,
          'token': token,
          'from': from,
          'to': to,
          'captured': const <Object?>[],
          'extra_roll': false,
          'seq': seq,
        },
      ),
    );
    await flush();
  }

  Future<void> reject(String moveText) async {
    transport.pushText(
      _frame(
        type: 'error',
        re: _idOf(moveText),
        data: <String, Object?>{
          'code': 'ILLEGAL_MOVE',
          'message': 'race: ILLEGAL_MOVE',
        },
      ),
    );
    await flush();
  }

  Future<void> pushFrame(String type, Map<String, Object?> data) async {
    seq += 1;
    transport.pushText(
      _frame(type: type, data: <String, Object?>{...data, 'seq': seq}),
    );
    await flush();
  }

  Future<void> steps_(int n) async {
    for (int i = 0; i < n; i++) {
      await tester.pump(kTokenStepDuration);
    }
  }

  // --- reading the board ---

  double get _side => tester.getSize(find.byType(LudoBoard)).width;

  Offset expectedCenter(int seat, int tokenIndex, int progress) {
    final double cell = _side / 15;
    final BoardCell c = toView(
      cellFor(seat: seat, progress: progress, tokenIndex: tokenIndex),
      viewQuarters(0),
    );
    final double fan = progress == -1 ? 0 : cell * 0.12;
    final double dx = tokenIndex.isEven ? -fan : fan;
    final double dy = tokenIndex < 2 ? -fan : fan;
    return Offset(c.col * cell + cell / 2 + dx, c.row * cell + cell / 2 + dy);
  }

  /// The board square's top-left in the window. The LudoBoard widget is
  /// taller than its square, so it is measured once from a token that rests
  /// for the whole scenario (my token 3, never legal and never tapped).
  Offset origin = Offset.zero;

  void calibrate(int restingProgress) {
    origin =
        tester.getCenter(find.byKey(const Key('token-0-3'))) -
        expectedCenter(0, 3, restingProgress);
  }

  Offset drawn(int seat, int tokenIndex) =>
      tester.getCenter(find.byKey(Key('token-$seat-$tokenIndex'))) - origin;

  double distance(int seat, int tokenIndex, int progress) =>
      (drawn(seat, tokenIndex) - expectedCenter(seat, tokenIndex, progress))
          .distance;

  /// Which of [candidates] the token is drawn on (within 0.5 px), or null.
  int? drawnAmong(int seat, int tokenIndex, Iterable<int> candidates) {
    for (final int p in candidates) {
      if (distance(seat, tokenIndex, p) <= 0.5) {
        return p;
      }
    }
    return null;
  }

  void expectAt(
    int seat,
    int tokenIndex,
    int progress,
    String because, {
    double tolerance = 0.5,
  }) {
    final double d = distance(seat, tokenIndex, progress);
    expect(
      d <= tolerance,
      isTrue,
      reason:
          '$because: token-$seat-$tokenIndex expected on the square of '
          'progress $progress (${expectedCenter(seat, tokenIndex, progress)}), '
          'actual ${drawn(seat, tokenIndex)}, ${d.toStringAsFixed(1)}px away '
          '($scenario)',
    );
  }

  void expectInFlight(int seat, int tokenIndex, int from, String because) {
    final double a = distance(seat, tokenIndex, from);
    final double b = distance(seat, tokenIndex, -1);
    expect(
      a > 1 && b > 1,
      isTrue,
      reason:
          '$because: token-$seat-$tokenIndex expected mid capture flight, '
          'not on its old square (progress $from, ${a.toStringAsFixed(1)}px '
          'away) and not in the yard (${b.toStringAsFixed(1)}px away) '
          '($scenario)',
    );
  }
}

Future<_Rig> _mount(
  WidgetTester tester, {
  required String scenario,
  required List<int> mine,
  List<int> theirs = const <int>[-1, -1, -1, -1],
  required Map<String, Object?> turn,
  bool disableAnimations = false,
}) async {
  final _Connector connector = _Connector();
  final FakeTransport transport = FakeTransport();
  connector.enqueue(transport);
  final RoomController controller = RoomController(
    serverUrl: Uri.parse(_testUrl),
    connect: connector.call,
  );
  addTearDown(controller.dispose);

  final Future<void> future = controller.createRoom(name: 'Sam', players: 2);
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump();
  final String id = _idOf(transport.sentRaw.last);
  transport.pushText(
    _frame(
      type: 'seat_assigned',
      data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
    ),
  );
  transport.pushText(
    _frame(
      type: 'room',
      re: id,
      data: _roomJson(
        seats: <Map<String, Object?>>[
          _seatJson(0, name: 'Sam', tokens: mine),
          _seatJson(1, name: 'Bob', tokens: theirs),
        ],
        turn: turn,
      ),
    ),
  );
  await future;

  final _FakeFeedbackService fake = _FakeFeedbackService();
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _harness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: fake,
        child: GameScreen(controller: controller),
      ),
      disableAnimations: disableAnimations,
    ),
  );
  await tester.pump();
  final _Rig rig = _Rig(tester, controller, transport, fake)
    ..scenario = scenario
    ..calibrate(mine[3]);
  return rig;
}

/// The common await_move: I hold face [face] (the only queued face), tokens 0
/// and 1 legal. Two legal tokens, so no unique-legal hold arms.
Map<String, Object?> _myTurn({
  int face = 4,
  List<int> legal = const <int>[0, 1],
}) => _turnJson(
  seat: 0,
  phase: 'await_move',
  k: 1,
  value: face,
  legal: legal,
  queue: <int>[face],
);

const List<int> _mine = <int>[3, 10, 20, 30];

void main() {
  // ==========================================================================
  // L1: the walk starts on the tap
  // ==========================================================================
  group('L1 the walk starts on the tap', () {
    testWidgets(
      'L1 tap path: token 3 face 4, no moved frame: still on 3 one frame '
      'after the tap, then 4, 5, 6, 7 one square per kTokenStepDuration',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0 tap, no reply',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        rig.expectAt(0, 0, 3, 'one frame after the tap');
        for (final int progress in <int>[4, 5, 6, 7]) {
          await tester.pump(kTokenStepDuration);
          rig.expectAt(
            0,
            0,
            progress,
            'no moved frame has arrived; the local walk should be on '
            'progress $progress',
          );
        }
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
      },
    );

    testWidgets(
      'L1 yard exit: token in the yard, face 6, no moved frame: after one '
      'kTokenStepDuration it is on progress 0',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=[-1,10,20,30] face=6 token=0 tap, no reply',
          mine: const <int>[-1, 10, 20, 30],
          turn: _myTurn(face: 6),
        );
        final String move = await rig.tap(0);
        rig.expectAt(0, 0, -1, 'one frame after the tap');
        await tester.pump(kTokenStepDuration);
        rig.expectAt(0, 0, 0, 'one step after the tap, no moved frame');
        await rig.pushMoved(move, seat: 0, token: 0, from: -1, to: 0);
      },
    );

    testWidgets(
      'L1 reduced motion: the walk runs at kTokenStepDurationReduced per '
      'square from the tap',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0 tap, reduced motion',
          mine: _mine,
          turn: _myTurn(),
          disableAnimations: true,
        );
        final String move = await rig.tap(0);
        rig.expectAt(0, 0, 3, 'one frame after the tap');
        for (final int progress in <int>[4, 5, 6, 7]) {
          await tester.pump(kTokenStepDurationReduced);
          rig.expectAt(
            0,
            0,
            progress,
            'reduced motion, no moved frame: expected progress $progress',
          );
        }
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
      },
    );

    testWidgets(
      'L1 unique-legal hold path: the held move commits and the token walks '
      'one square per kTokenStepDuration with no moved frame',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=5 unique legal token 0, hold commit',
          mine: _mine,
          turn: _myTurn(face: 5, legal: const <int>[0]),
        );
        await tester.pump();
        final int before = rig.transport.sentRaw.length;
        await tester.pump(kAutoMoveHold + const Duration(milliseconds: 100));
        final List<String> moves = rig.movesSince(before);
        expect(
          moves,
          hasLength(1),
          reason:
              'fixture: the hold must commit exactly one move after '
              'kAutoMoveHold, got ${moves.length} (${rig.scenario})',
        );
        // The walk started at the commit, which is at most one hold-timer
        // firing before this frame: the token is at 3 or already at 4.
        final int? now = rig.drawnAmong(0, 0, <int>[3, 4, 5]);
        expect(
          now,
          isNotNull,
          reason:
              'right after the hold committed the token should be on 3 or '
              'the first square after it; it is at ${rig.drawn(0, 0)} '
              '(${rig.scenario})',
        );
        await rig.steps_(1);
        await rig.steps_(1);
        rig.expectAt(
          0,
          0,
          now! + 2,
          'two steps after the hold committed, no moved frame',
        );
        await rig.steps_(8);
        rig.expectAt(
          0,
          0,
          8,
          'the whole walk 3 -> 8 has had time, no moved frame',
        );
        await rig.pushMoved(moves.single, seat: 0, token: 0, from: 3, to: 8);
      },
    );

    testWidgets(
      'L1 no prediction past 57: token 54 with face 4 (a legal claim the '
      'geometry cannot honour) does not walk',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=[54,10,20,30] face=4 token=0 (54+4 > 57)',
          mine: const <int>[54, 10, 20, 30],
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(3);
        rig.expectAt(0, 0, 54, 'a destination past 57 is never predicted');
        await rig.reject(move);
      },
    );

    testWidgets(
      'L1 unknown face: two faces queued and no legal_by_face, so no face '
      'goes out and nothing is predicted',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine queue=[6,4] no legal_by_face token=0',
          mine: _mine,
          turn: _turnJson(
            seat: 0,
            phase: 'await_move',
            k: 1,
            value: 6,
            legal: const <int>[0, 1],
            queue: const <int>[6, 4],
          ),
        );
        final String move = await rig.tap(0);
        expect(
          _decode(move)['d'] as Map<String, Object?>,
          isNot(contains('face')),
          reason:
              'fixture: this room is meant to send a move with no face; the '
              'frame was $move (${rig.scenario})',
        );
        await rig.steps_(4);
        rig.expectAt(0, 0, 3, 'with the face unknown nothing is predicted');
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 9);
      },
    );
  });

  // ==========================================================================
  // L2: how long the local walk lasts
  // ==========================================================================
  group('L2 the local walk ends on truth, a dropped guard or a new turn', () {
    testWidgets(
      'L2a truth arrives at the same square: the board draws truth from then '
      'on (the token rests on 7 and stays there)',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, moved 3->7 after the walk',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(4);
        rig.expectAt(0, 0, 7, 'the local walk has landed');
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
        await rig.steps_(3);
        rig.expectAt(0, 0, 7, 'after truth arrived');
      },
    );

    testWidgets(
      'L2c the turn moves on (a new k, a rolled by seat 1) with the token '
      'still at its old progress and no moved for it: the token goes back to '
      'truth, never left on a predicted square',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, turn_passed + rolled k=2',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(2);
        rig.expectAt(0, 0, 5, 'fixture: the walk is under way');
        await rig.pushFrame('turn_passed', <String, Object?>{
          'seat': 0,
          'reason': 'no_legal_move',
        });
        await rig.pushFrame('rolled', <String, Object?>{
          'seat': 1,
          'value': 6,
          'legal': const <int>[0],
          'deadline_ms': 45000,
          'k': 2,
        });
        await rig.steps_(6);
        rig.expectAt(
          0,
          0,
          3,
          'the turn is no longer k=1 and truth still has the token on 3',
        );
        await rig.reject(move);
        await rig.steps_(2);
        rig.expectAt(0, 0, 3, 'after the late refusal as well');
      },
    );
  });

  // ==========================================================================
  // L3: truth equal to the prediction means no second walk
  // ==========================================================================
  group('L3 truth equal to the prediction: no second walk', () {
    testWidgets('L3 truth equal to prediction, moved after the walk landed: ticks == '
        'to - from (4) before the frame and still 4 long after it, the token '
        'never leaves 7', (WidgetTester tester) async {
      final _Rig rig = await _mount(
        tester,
        scenario: 'mine=$_mine face=4 token=0, moved 3->7 after the walk',
        mine: _mine,
        turn: _myTurn(),
      );
      final String move = await rig.tap(0);
      await rig.steps_(4);
      expect(
        rig.steps,
        4,
        reason:
            'four squares walked locally, one step cue per square, before '
            'any moved frame; recorded ${rig.fake.recorded} (${rig.scenario})',
      );
      await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
      rig.expectAt(0, 0, 7, 'the frame arrives: no jump back');
      await rig.steps_(6);
      rig.expectAt(0, 0, 7, 'six steps after the frame');
      expect(
        rig.steps,
        4,
        reason:
            'truth equal to the prediction must not walk the mover a '
            'second time: expected 4 step cues in all, got ${rig.steps}; '
            'recorded ${rig.fake.recorded} (${rig.scenario})',
      );
    });

    testWidgets(
      'L3 truth equal to prediction, moved during the walk (after 2 of 4 '
      'squares): no jump, the walk goes on 6, 7, ticks total exactly 4',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, moved 3->7 after 2 squares',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(2);
        rig.expectAt(0, 0, 5, 'two squares into the local walk');
        expect(
          rig.steps,
          2,
          reason:
              'two squares walked, expected 2 step cues, got ${rig.steps} '
              '(${rig.scenario})',
        );
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
        rig.expectAt(0, 0, 5, 'the frame lands mid-walk: no jump');
        await rig.steps_(1);
        rig.expectAt(0, 0, 6, 'the walk goes on');
        await rig.steps_(1);
        rig.expectAt(0, 0, 7, 'the walk lands');
        await rig.steps_(6);
        rig.expectAt(0, 0, 7, 'rests on 7');
        expect(
          rig.steps,
          4,
          reason:
              'expected exactly to - from = 4 step cues, got ${rig.steps}; '
              'recorded ${rig.fake.recorded} (${rig.scenario})',
        );
      },
    );

    testWidgets(
      'L3 truth equal to prediction, moved on the first frame after the '
      'tap: one walk 4, 5, 6, 7, ticks total 4',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, moved 3->7 at once',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
        rig.expectAt(0, 0, 3, 'the frame lands before any step: no jump');
        for (final int progress in <int>[4, 5, 6, 7]) {
          await tester.pump(kTokenStepDuration);
          rig.expectAt(0, 0, progress, 'one walk, square by square');
        }
        await rig.steps_(6);
        expect(
          rig.steps,
          4,
          reason:
              'expected 4 step cues, got ${rig.steps}; recorded '
              '${rig.fake.recorded} (${rig.scenario})',
        );
      },
    );

    testWidgets(
      'L3 yard exit, truth equal to prediction: exactly 1 tick before and '
      'after the frame',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=[-1,10,20,30] face=6 token=0, moved -1->0',
          mine: const <int>[-1, 10, 20, 30],
          turn: _myTurn(face: 6),
        );
        final String move = await rig.tap(0);
        await rig.steps_(1);
        expect(
          rig.steps,
          1,
          reason:
              'the yard exit is one square: expected 1 step cue before the '
              'moved frame, got ${rig.steps} (${rig.scenario})',
        );
        await rig.pushMoved(move, seat: 0, token: 0, from: -1, to: 0);
        await rig.steps_(4);
        rig.expectAt(0, 0, 0, 'on the start square');
        expect(
          rig.steps,
          1,
          reason:
              'no second walk for a yard exit: expected 1 step cue in all, '
              'got ${rig.steps} (${rig.scenario})',
        );
      },
    );
  });

  // ==========================================================================
  // L4: a capture in truth waits for the mover to land
  // ==========================================================================
  group('L4 a capture in truth: the victim waits, then flies', () {
    // Seat 1 token 2 at progress 46 shares the square seat 0 reaches at 7.
    const List<int> theirs = <int>[-1, -1, 46, -1];

    testWidgets(
      'L4 moved with a capture arrives after the local walk landed: the '
      'victim has stayed on its square, then flies home over '
      'kCaptureFlightDuration; capturedOther plays once and only after the '
      'frame',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine theirs=$theirs face=4, capture after walk',
          mine: _mine,
          theirs: theirs,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(4);
        // The mover and the victim share square 7 until truth arrives, so the
        // board fans them: each sits off the centre by less than half a
        // square, never on 6 or 8.
        rig.expectAt(0, 0, 7, 'the local walk has landed', tolerance: 12);
        rig.expectAt(1, 2, 46, 'the victim waits for truth', tolerance: 12);
        expect(
          rig.fake.count(FeedbackCue.capturedOther),
          0,
          reason:
              'no capture cue before the server says so; recorded '
              '${rig.fake.recorded} (${rig.scenario})',
        );

        await rig.pushMoved(
          move,
          seat: 0,
          token: 0,
          from: 3,
          to: 7,
          captured: const <(int, int)>[(1, 2)],
        );
        rig.expectAt(
          1,
          2,
          46,
          'one frame after the capture frame',
          tolerance: 12,
        );
        await tester.pump(kCaptureFlightDuration ~/ 2);
        rig.expectInFlight(1, 2, 46, 'half a flight after the frame');
        await tester.pump(kCaptureFlightDuration);
        rig.expectAt(1, 2, -1, 'a full flight after the frame');
        rig.expectAt(0, 0, 7, 'the mover rests on 7');
        expect(
          rig.fake.count(FeedbackCue.capturedOther),
          1,
          reason:
              'capturedOther comes from the frame, exactly once; recorded '
              '${rig.fake.recorded} (${rig.scenario})',
        );
        expect(
          rig.steps,
          4,
          reason:
              'one walk only: expected 4 step cues, got ${rig.steps} '
              '(${rig.scenario})',
        );
      },
    );

    testWidgets(
      'L4 moved with a capture arrives mid-walk (after 2 squares): the '
      'victim stays drawn on its square until the mover has landed, then '
      'flies; the mover does not jump',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine theirs=$theirs face=4, capture mid-walk',
          mine: _mine,
          theirs: theirs,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(2);
        rig.expectAt(0, 0, 5, 'two squares into the local walk');
        await rig.pushMoved(
          move,
          seat: 0,
          token: 0,
          from: 3,
          to: 7,
          captured: const <(int, int)>[(1, 2)],
        );
        rig.expectAt(
          0,
          0,
          5,
          'the frame lands mid-walk: the mover is not moved',
        );
        rig.expectAt(1, 2, 46, 'the victim has not left its square');
        await rig.steps_(1);
        rig.expectAt(0, 0, 6, 'the walk goes on');
        rig.expectAt(1, 2, 46, 'the victim waits while the mover walks');
        expect(
          rig.fake.count(FeedbackCue.capturedOther),
          0,
          reason:
              'the capture cue waits for the mover to land; recorded '
              '${rig.fake.recorded} (${rig.scenario})',
        );
        await rig.steps_(1);
        rig.expectAt(0, 0, 7, 'the mover has landed');
        await tester.pump(kCaptureFlightDuration ~/ 2);
        rig.expectInFlight(1, 2, 46, 'half a flight after the landing');
        await tester.pump(kCaptureFlightDuration);
        rig.expectAt(1, 2, -1, 'a full flight after the landing');
        expect(
          rig.fake.count(FeedbackCue.capturedOther),
          1,
          reason:
              'capturedOther exactly once; recorded ${rig.fake.recorded} '
              '(${rig.scenario})',
        );
        expect(
          rig.steps,
          4,
          reason:
              'one walk only: expected 4 step cues, got ${rig.steps} '
              '(${rig.scenario})',
        );
      },
    );
  });

  // ==========================================================================
  // L5: truth that differs from the prediction wins
  // ==========================================================================
  group('L5 truth that differs from the prediction wins', () {
    testWidgets(
      'L5 truth lands 4 squares ahead of where the token is drawn (drawn on '
      '5, truth to 9): it travels there, never off the road between',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, truth 3->9 after 2 squares',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(2);
        rig.expectAt(0, 0, 5, 'two squares into the local walk');
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 9);
        int last = 5;
        for (int i = 0; i < 4; i++) {
          await tester.pump(kTokenStepDuration);
          final int? at = rig.drawnAmong(0, 0, <int>[5, 6, 7, 8, 9]);
          expect(
            at,
            isNotNull,
            reason:
                'step ${i + 1} after truth: the token must be on the road '
                '5..9 (neither prediction nor truth is a place off it); it '
                'is at ${rig.drawn(0, 0)} (${rig.scenario})',
          );
          expect(
            at! >= last,
            isTrue,
            reason:
                'the token must not step back: was $last, now $at '
                '(${rig.scenario})',
          );
          last = at;
        }
        rig.expectAt(0, 0, 9, 'four steps after truth said 9');
      },
    );

    testWidgets(
      'L5 truth behind the drawn token (drawn on 7, truth to 5): the board '
      'snaps to truth',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, truth 3->5 after the walk',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(4);
        rig.expectAt(0, 0, 7, 'the local walk has landed');
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 5);
        await tester.pump();
        rig.expectAt(0, 0, 5, 'one frame after a truth behind the drawn token');
      },
    );

    testWidgets(
      'L5 truth far ahead (drawn on 4, truth to 20): the board snaps to '
      'truth',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, truth 3->20 after 1 square',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(1);
        rig.expectAt(0, 0, 4, 'one square into the local walk');
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 20);
        await tester.pump();
        rig.expectAt(0, 0, 20, 'one frame after a truth 16 squares ahead');
      },
    );
  });

  // ==========================================================================
  // L6: a refusal takes the token back and leaves nothing behind
  // ==========================================================================
  group('L6 a refusal', () {
    testWidgets(
      'L6 refusal mid-walk: the token returns to its truth square 3, the '
      'lift clears, the rings come back',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0, ILLEGAL_MOVE after 2 squares',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        await rig.steps_(2);
        rig.expectAt(0, 0, 5, 'fixture: the walk is under way');
        await rig.reject(move);
        await rig.steps_(6);
        rig.expectAt(0, 0, 3, 'after the refusal, on truth');
        expect(
          find.byKey(_liftKey(0, 0)),
          findsNothing,
          reason: 'the lift must clear on a refusal (${rig.scenario})',
        );
        expect(
          find.byKey(const Key('board-legal-ring-0-0')),
          findsOneWidget,
          reason:
              'the legal ring of token 0 comes back on a refusal '
              '(${rig.scenario})',
        );
      },
    );

    testWidgets(
      'L6 no override is left behind: after a refusal the next legal tap, '
      'on another token, walks normally',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4, refuse token 0, then tap token 1',
          mine: _mine,
          turn: _myTurn(),
        );
        final String first = await rig.tap(0);
        await rig.steps_(2);
        await rig.reject(first);
        await rig.steps_(4);
        rig.expectAt(0, 0, 3, 'token 0 is back on truth');

        final String second = await rig.tap(1);
        rig.expectAt(0, 1, 10, 'one frame after the second tap');
        await rig.steps_(1);
        rig.expectAt(0, 1, 11, 'the second token walks on its own tap');
        await rig.steps_(3);
        rig.expectAt(0, 1, 14, 'and lands');
        rig.expectAt(0, 0, 3, 'token 0 is untouched by the old refusal');
        await rig.pushMoved(second, seat: 0, token: 1, from: 10, to: 14);
      },
    );
  });

  // ==========================================================================
  // L7: only the mover's own seat predicts
  // ==========================================================================
  group('L7 only my own seat predicts', () {
    testWidgets(
      'L7 the opponent moves on its turn: nothing walks on its own, and '
      'the walk starts on the moved frame as today',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine theirs=[3,...] seat 1 to move 3->7',
          mine: _mine,
          theirs: const <int>[3, -1, -1, -1],
          turn: _turnJson(
            seat: 1,
            phase: 'await_move',
            k: 1,
            value: 4,
            legal: const <int>[0],
            queue: const <int>[4],
          ),
        );
        await rig.steps_(3);
        rig.expectAt(1, 0, 3, 'before its moved frame the opponent is still');
        await rig.pushOtherMoved(seat: 1, token: 0, from: 3, to: 7);
        rig.expectAt(1, 0, 3, 'one frame after the opponent moved frame');
        for (final int progress in <int>[4, 5, 6, 7]) {
          await tester.pump(kTokenStepDuration);
          rig.expectAt(
            1,
            0,
            progress,
            'the opponent walks from its frame',
            tolerance: 4,
          );
        }
        expect(
          rig.steps,
          0,
          reason:
              'an opponent routine move plays no step cue; recorded '
              '${rig.fake.recorded} (${rig.scenario})',
        );
      },
    );

    testWidgets(
      'L7 a tap on my token while it is the opponent turn sends nothing and '
      'predicts nothing',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine seat 1 to move, tap my token 0',
          mine: _mine,
          theirs: const <int>[3, -1, -1, -1],
          turn: _turnJson(
            seat: 1,
            phase: 'await_move',
            k: 1,
            value: 4,
            legal: const <int>[0],
            queue: const <int>[4],
          ),
        );
        final int before = rig.transport.sentRaw.length;
        await tester.tap(find.byKey(_hitKey(0, 0)));
        await tester.pump();
        expect(
          rig.movesSince(before),
          isEmpty,
          reason: 'a tap out of turn must send no move (${rig.scenario})',
        );
        await rig.steps_(4);
        rig.expectAt(0, 0, 3, 'an out-of-turn tap predicts nothing');
      },
    );

    testWidgets(
      'L7 a tap on an illegal token of mine sends nothing and predicts '
      'nothing',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 legal=[1], tap token 0',
          mine: _mine,
          turn: _myTurn(legal: const <int>[1, 2]),
        );
        final int before = rig.transport.sentRaw.length;
        await tester.tap(find.byKey(_hitKey(0, 0)));
        await tester.pump();
        expect(
          rig.movesSince(before),
          isEmpty,
          reason: 'an illegal tap must send no move (${rig.scenario})',
        );
        await rig.steps_(4);
        rig.expectAt(0, 0, 3, 'an illegal tap predicts nothing');
      },
    );
  });

  // ==========================================================================
  // L8: the lift keeps its rules, the lifted token walks
  // ==========================================================================
  group('L8 the lift', () {
    testWidgets(
      'L8 the lift is on from the tap frame, the lifted token walks, and '
      'the lift clears when truth arrives',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0 tap',
          mine: _mine,
          turn: _myTurn(),
        );
        final String move = await rig.tap(0);
        expect(
          find.byKey(_liftKey(0, 0)),
          findsOneWidget,
          reason:
              'the lift is present one frame after the tap (${rig.scenario})',
        );
        await rig.steps_(2);
        expect(
          find.byKey(_liftKey(0, 0)),
          findsOneWidget,
          reason:
              'the lift stays while the move is unanswered, as today '
              '(${rig.scenario})',
        );
        rig.expectAt(0, 0, 5, 'the lifted token walks');
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
        expect(
          find.byKey(_liftKey(0, 0)),
          findsNothing,
          reason: 'the lift clears when moved arrives (${rig.scenario})',
        );
      },
    );
  });

  // ==========================================================================
  // L9: no protocol change
  // ==========================================================================
  group('L9 no protocol change', () {
    testWidgets(
      'L9 a tap puts exactly one move frame on the wire, carrying only the '
      'token (and a face), nothing new',
      (WidgetTester tester) async {
        final _Rig rig = await _mount(
          tester,
          scenario: 'mine=$_mine face=4 token=0 tap',
          mine: _mine,
          turn: _myTurn(),
        );
        final int before = rig.transport.sentRaw.length;
        final String move = await rig.tap(0);
        final Map<String, Object?> data =
            _decode(move)['d']! as Map<String, Object?>;
        expect(
          data.keys.toSet().difference(<String>{'token', 'face'}),
          isEmpty,
          reason:
              'the move frame may carry only token and face; got '
              '${data.keys.toList()} (${rig.scenario})',
        );
        expect(data['token'], 0, reason: 'the tapped token (${rig.scenario})');
        await rig.steps_(4);
        expect(
          rig.transport.sentRaw.length - before,
          1,
          reason:
              'the local walk sends nothing more: expected 1 frame, got '
              '${rig.transport.sentRaw.length - before} (${rig.scenario})',
        );
        await rig.pushMoved(move, seat: 0, token: 0, from: 3, to: 7);
      },
    );
  });
}
