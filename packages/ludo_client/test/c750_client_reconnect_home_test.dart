// Order 750t: docs/PROTOCOL.md section 43 items 5, 6 and 7 (client), written
// from the section text alone.
//
//   item 5  ALREADY_IN_ROOM: with a stored seat record naming that room code
//           the client resumes at once with that seat token (no menu, no
//           tap); with no such record Home shows the line "You are already
//           in a game" and nothing else.
//   item 6  the automatic reconnect ladder keeps (1, 2, 4, 8, 15 s) and then
//           repeats 15 s up to a total of 3 minutes from the drop, none after;
//           onAppResumed restarts it at once; while it runs the game screen
//           shows the reconnecting state, when it ends the connection-lost
//           card with Reconnect stays; a refusal that is not retryable
//           (NO_SUCH_ROOM, BAD_SEAT_TOKEN) stops it and clears the record.
//   item 7  home-rejoin-button shows for a record under 60 minutes whose room
//           is not reported finished or gone, after a dropped socket as much
//           as after a back; its tap sends resume for the same seat.
//
// Rig: the real HomeScreen, RoomRoute, GameScreen and a real RoomController
// per controller the factory hands out, over a FakeTransport per connect (the
// rig of test/c669_dropped_player_resumes_test.dart, copied, not imported).
// The factory hands out controllers built with kAutoReconnectDelays, the
// schedule the app ships. Time is the test binding's fake clock, advanced in
// whole-second pumps; nothing sleeps.
//
// Names taken from the section text and used as written: ALREADY_IN_ROOM,
// kAutoReconnectDelays, home-rejoin-button, the text "You are already in a
// game". Names guessed from the existing code: the connection-lost card
// (game-screen-connection-lost), its Reconnect button
// (game-screen-reconnect-button), its reconnecting line
// (game-screen-reconnecting) and its Leave (game-screen-leave-button).
//
// AMBIGUITY (listed in the order's report):
//   A1  Item 6 says "(1, 2, 4, 8, 15 s) and then repeats 15 s up to a total of
//       3 minutes", item 8 says "nine attempts to 3 minutes". The two do not
//       agree: 30 s of ladder plus 15 s repeats to 180 s is 15 attempts, at
//       1, 3, 7, 15, 30, 45, ... 180 s. These cases pin item 6.
//   A2  "with the attempt in sight" is not given a widget; the cases only
//       require the existing reconnecting line to be on screen.
//   A3  the Arabic wording of the "already in a game" line is not given, so
//       only the English line is read.
//
// Reproduce any case alone with
//   flutter test test/c750_client_reconnect_home_test.dart --plain-name '<id>'

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/deep_link.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/server_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

// Create Room sits in the Play with friends sheet; its entry is this button.
const Key _createKey = Key('home-friends-button');
const Key _joinKey = Key('join-room-button');
const Key _codeKey = Key('room-code-field');
const Key _rejoinKey = Key('home-rejoin-button');
const Key _appBarLeaveKey = Key('game-screen-appbar-leave');
const Key _leaveConfirmLeaveKey = Key('game-leave-confirm-leave');
const Key _lostLeaveKey = Key('game-screen-leave-button');
const Key _lostCardKey = Key('game-screen-connection-lost');
const Key _reconnectButtonKey = Key('game-screen-reconnect-button');
const Key _reconnectingKey = Key('game-screen-reconnecting');
const Key _lobbyLeaveKey = Key('lobby-leave-button');

const String _alreadyEn = 'You are already in a game';
const String _testUrl = 'wss://c750-test.invalid/ws';
const String _file = 'c750_client_reconnect_home_test.dart';

const String _codeA = 'K7M2QP';
const String _codeB = 'W4X9HN';
const String _token = 'tok-c750-seat-0001';
const String _verifyUrl = 'https://c750-test.invalid/v/7f3a9c1e5b2d4068';

const String _seatPrefsKey = 'session.seat';

final DateTime _base = DateTime.utc(2026, 12, 5, 12);

/// Section 43 item 6, as a list of seconds since the drop.
final List<int> _ladderTimes = <int>[
  1, 3, 7, 15, //
  for (int t = 30; t <= 180; t += 15) t,
];

int _serverIdSeq = 0;
String _nextServerId() =>
    'c750-srv-id-${(++_serverIdSeq).toString().padLeft(6, '0')}';

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;
String _idOf(String s) => _decode(s)['id']! as String;
String _typeOf(String s) => _decode(s)['t']! as String;
Map<String, Object?> _dataOf(String s) =>
    _decode(s)['d']! as Map<String, Object?>;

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

Map<String, Object?> _wireSeat(int seat, String name, List<int> tokens) =>
    <String, Object?>{
      'seat': seat,
      'name': name,
      'connected': true,
      'tokens': tokens,
      'client_seed': null,
      'seed_origin': null,
    };

Map<String, Object?> _wireRoom({
  required String code,
  required String state,
  required int seq,
}) {
  final bool lobby = state == 'LOBBY';
  final bool finished = state == 'FINISHED';
  return <String, Object?>{
    'code': code,
    'state': state,
    'host_seat': 0,
    'players': 2,
    'rules': const <String, Object?>{
      'blocks': false,
      'capture_bonus': true,
      'turn_seconds': 45,
    },
    'chain_commit': 'a' * 64,
    'chain_index': 0,
    'game_id': lobby ? null : '7f3a9c1e5b2d4068',
    'client_seeds': lobby ? null : '0:host-seed|1:guest-seed',
    'seats': <Map<String, Object?>>[
      _wireSeat(
        0,
        'Host',
        finished ? const <int>[57, 57, 57, 57] : const <int>[-1, -1, -1, -1],
      ),
      _wireSeat(
        1,
        'Guest',
        finished ? const <int>[57, 57, 12, -1] : const <int>[-1, -1, -1, -1],
      ),
    ],
    'turn': lobby
        ? null
        : <String, Object?>{
            'seat': 0,
            'phase': finished ? 'finished' : 'await_roll',
            'deadline_ms': finished ? 0 : 45000,
            'k': finished ? 8 : 0,
          },
    'winner': finished ? 0 : null,
    if (finished) 'verify_url': _verifyUrl,
    'seq': seq,
  };
}

class _Tracked extends RoomController {
  _Tracked({
    required super.serverUrl,
    required super.connect,
    required super.autoReconnectDelays,
    super.autoReconnectBudget,
  });

  bool wasDisposed = false;

  @override
  void dispose() {
    wasDisposed = true;
    super.dispose();
  }
}

/// A fresh controller per call, a fresh [FakeTransport] per successful
/// connect. [failConnects] makes every connect throw (the network is down);
/// every connect call, failed or not, is stamped with [now] (seconds on the
/// case's own timeline).
class _Rig {
  _Rig({this.ladder = true});

  final bool ladder;
  final List<_Tracked> controllers = <_Tracked>[];
  final List<FakeTransport> transports = <FakeTransport>[];
  final List<int> attempts = <int>[];
  bool failConnects = false;
  int now = 0;

  Future<WireTransport> _connect(Uri url) async {
    attempts.add(now);
    if (failConnects) {
      throw const SocketException('c750: the network is down');
    }
    final FakeTransport t = FakeTransport();
    transports.add(t);
    return t;
  }

  RoomController call() {
    final _Tracked c = _Tracked(
      serverUrl: Uri.parse(_testUrl),
      connect: _connect,
      autoReconnectDelays: ladder ? kAutoReconnectDelays : const <Duration>[],
      autoReconnectBudget: ladder ? kAutoReconnectBudget : Duration.zero,
    );
    controllers.add(c);
    return c;
  }

  FakeTransport get last => transports.last;
  _Tracked get lastController => controllers.last;

  List<String> sent(String type, {int from = 0}) => <String>[
    for (int i = from; i < transports.length; i += 1)
      for (final String s in transports[i].sentRaw)
        if (_typeOf(s) == type) s,
  ];

  void disposeAll() {
    for (final _Tracked c in controllers) {
      if (!c.wasDisposed) {
        c.dispose();
      }
    }
  }
}

class _Clock {
  DateTime now = _base;
  DateTime read() => now;
}

class _Links {
  final StreamController<Uri> _c = StreamController<Uri>.broadcast();
  Stream<Uri> open() => _c.stream;
  Future<void> close() => _c.close();
}

Widget _app(_Rig rig, _Clock clock, _Links links, {Locale? locale}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: HomeScreen(
      onToggleLocale: () {},
      controllerFactory: rig.call,
      initialLinkReader: noInitialLink,
      linkStream: links.open,
      clock: clock.read,
    ),
  );
}

Future<void> _pumpBounded(WidgetTester tester, {int frames = 6}) async {
  for (int i = 0; i < frames; i += 1) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _drainStore(WidgetTester tester) async {
  await tester.runAsync(() => pumpEventQueue());
}

Future<List<String>?> _storedSeat() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  return prefs.getStringList(_seatPrefsKey);
}

/// A record as an app from before the saved time was kept: Home shows the
/// Rejoin control and does not resume on its own at mount.
void _seedRecord(String code) {
  SharedPreferences.setMockInitialValues(<String, Object>{
    _seatPrefsKey: <String>[code, '0', _token],
  });
}

class _World {
  _World(this.tester, this.id, {bool ladder = true})
    : rig = _Rig(ladder: ladder);

  final WidgetTester tester;
  final String id;
  final _Rig rig;
  final _Clock clock = _Clock();
  final _Links links = _Links();
  final List<String> steps = <String>[];
  int seq = 0;
  String code = _codeA;

  String why(String message) =>
      '$id: $message. steps: ${steps.join(' > ')}. '
      "reproduce: cd packages/ludo_client && flutter test test/$_file "
      "--plain-name '$id'";

  Future<void> mount() async {
    steps.add('mount Home');
    await tester.pumpWidget(_app(rig, clock, links));
    await _pumpBounded(tester);
    await _drainStore(tester);
    await _pumpBounded(tester, frames: 2);
  }

  Future<void> tap(Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await tester.tap(find.byKey(key));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> typeCode(String text) async {
    if (find.byKey(_codeKey).evaluate().isEmpty) {
      await enterName(tester, 'Player');
      await openCodeEntry(tester);
    }
    await tester.enterText(find.byKey(_codeKey), text);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  /// Home, a Create tap, a LOBBY then a PLAYING room: seat 0 with [_token].
  Future<void> createAndPlay({String roomCode = _codeA}) async {
    code = roomCode;
    steps.add('create $roomCode');
    final int from = rig.transports.length;
    await enterName(tester, 'Player');
    await tester.ensureVisible(find.byKey(_createKey));
    await tapCreateRoom(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final List<String> creates = rig.sent('create_room', from: from);
    expect(creates, hasLength(1), reason: why('fixture: one create_room'));
    seq = 1;
    rig.last.pushText(
      _frame(
        type: 'seat_assigned',
        data: <String, Object?>{'seat': 0, 'seat_token': _token},
      ),
    );
    rig.last.pushText(
      _frame(
        type: 'room',
        re: _idOf(creates.single),
        data: _wireRoom(code: roomCode, state: 'LOBBY', seq: seq),
      ),
    );
    await _pumpBounded(tester, frames: 2);
    await pushRoom('PLAYING');
    expect(
      find.byType(GameScreen),
      findsOneWidget,
      reason: why('fixture: a PLAYING room shows the game'),
    );
  }

  Future<void> pushRoom(String state) async {
    seq += 1;
    steps.add('room $state seq $seq');
    rig.last.pushText(
      _frame(
        type: 'room',
        data: _wireRoom(code: code, state: state, seq: seq),
      ),
    );
    await tester.pump();
    await tester.pump();
    await _pumpBounded(tester, frames: 2);
    if (state == 'FINISHED') {
      for (final String raw in rig.last.sentRaw) {
        if (_typeOf(raw) == 'game_log' && !rig.last.isClosed) {
          rig.last.pushText(
            _frame(
              type: 'error',
              re: _idOf(raw),
              data: <String, Object?>{'code': 'RATE_LIMITED', 'message': ''},
            ),
          );
        }
      }
      await tester.pump();
      await tester.pump();
    }
    await _drainStore(tester);
  }

  /// The far side vanishes; the case's timeline starts at 0 here.
  Future<void> dropSocket() async {
    steps.add('socket ends from the far side (t=0)');
    rig.now = 0;
    rig.attempts.clear();
    rig.last.endFromFarSide();
    await tester.pump();
    await tester.pump();
    expect(
      rig.lastController.phase,
      RoomPhase.closed,
      reason: why('fixture: a vanished far side closes the phase'),
    );
  }

  /// Advances the fake clock [seconds] whole seconds, one pump each, moving
  /// the case's timeline with it.
  Future<void> advance(int seconds) async {
    steps.add('advance $seconds s from t=${rig.now}');
    for (int i = 0; i < seconds; i += 1) {
      rig.now += 1;
      await tester.pump(const Duration(seconds: 1));
    }
  }

  /// Advances to second [target] of the timeline.
  Future<void> advanceTo(int target) => advance(target - rig.now);

  Future<void> walkOffDead() async {
    steps.add('walk off through the connection-lost Leave');
    expect(
      find.byKey(_lostLeaveKey),
      findsOneWidget,
      reason: why('fixture: the connection-lost card must offer Leave'),
    );
    await tap(_lostLeaveKey);
    await settleHome();
  }

  Future<void> walkOffLive() async {
    steps.add('walk off through the corner Leave');
    await tap(_appBarLeaveKey);
    if (find.byKey(_leaveConfirmLeaveKey).evaluate().isNotEmpty) {
      await tap(_leaveConfirmLeaveKey);
    }
    await _pumpBounded(tester, frames: 3);
    final List<String> leaves = rig.sent('leave_room');
    if (leaves.isNotEmpty) {
      seq += 1;
      rig.last.pushText(
        _frame(
          type: 'presence',
          re: _idOf(leaves.last),
          data: <String, Object?>{'seat': 0, 'connected': false, 'seq': seq},
        ),
      );
    }
    await settleHome();
  }

  Future<void> settleHome() async {
    await _pumpBounded(tester, frames: 3);
    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    await _pumpBounded(tester, frames: 3);
    await _drainStore(tester);
    await _pumpBounded(tester, frames: 2);
  }

  void expectHomeCurrent() {
    final Finder home = find.byType(HomeScreen);
    expect(home, findsOneWidget, reason: why('Home must be mounted'));
    expect(
      ModalRoute.of(tester.element(home))?.isCurrent ?? false,
      isTrue,
      reason: why('the walk-off must land on Home'),
    );
  }

  void expectRejoinFor(String roomCode, String what) {
    final Finder rejoin = find.byKey(_rejoinKey);
    expect(
      rejoin,
      findsOneWidget,
      reason: why('$what; Home must show home-rejoin-button for $roomCode'),
    );
    final AppLocalizations loc = AppLocalizations.of(tester.element(rejoin));
    expect(
      find.descendant(
        of: rejoin,
        matching: find.text(loc.homeRejoinButton(roomCode)),
      ),
      findsOneWidget,
      reason: why('$what; the control must name the room $roomCode'),
    );
  }

  void expectNoRejoin(String what) {
    expect(
      find.byKey(_rejoinKey),
      findsNothing,
      reason: why('$what; Home must not show home-rejoin-button'),
    );
  }

  Future<void> expectStored(String what) async {
    await _drainStore(tester);
    final List<String>? seat = await _storedSeat();
    expect(
      seat,
      isNotNull,
      reason: why('$what; expected a stored seat record, found none'),
    );
    expect(seat![0], code, reason: why('$what; the record names ${seat[0]}'));
    expect(seat[2], _token, reason: why('$what; the stored token differs'));
  }

  Future<void> expectNotStored(String what) async {
    await _drainStore(tester);
    final List<String>? seat = await _storedSeat();
    expect(
      seat,
      isNull,
      reason: why('$what; expected no stored seat record, found $seat'),
    );
  }

  /// Answers the last resume the way the server does.
  Future<void> answerResume({String state = 'PLAYING'}) async {
    final String id = _idOf(rig.sent('resume').last);
    seq += 1;
    rig.last.pushText(
      _frame(
        type: 'seat_assigned',
        data: <String, Object?>{'seat': 0, 'seat_token': _token},
      ),
    );
    rig.last.pushText(
      _frame(
        type: 'room',
        re: id,
        data: _wireRoom(code: code, state: state, seq: seq),
      ),
    );
    await _pumpBounded(tester, frames: 3);
  }

  /// Answers the last request of [type] with an error frame.
  Future<void> refuse(
    String type,
    String errorCode, {
    Map<String, Object?> extra = const <String, Object?>{},
  }) async {
    steps.add('refuse the $type with $errorCode');
    rig.last.pushText(
      _frame(
        type: 'error',
        re: _idOf(rig.sent(type).last),
        data: <String, Object?>{'code': errorCode, 'message': '', ...extra},
      ),
    );
    await tester.pump();
    await tester.pump();
    await _pumpBounded(tester, frames: 3);
    await _drainStore(tester);
  }

  Future<void> finish() async {
    rig.failConnects = true;
    rig.disposeAll();
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    await links.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  // ---------------------------------------------------------------------
  // item 6: the ladder
  // ---------------------------------------------------------------------
  group('item 6: the schedule', () {
    test('the steps are 1, 2, 4, 8, 15 and the last repeats up to 180 s', () {
      final List<int> s = <int>[
        for (final Duration d in kAutoReconnectDelays) d.inSeconds,
      ];
      expect(s, <int>[
        1,
        2,
        4,
        8,
        15,
      ], reason: 'item 6: the first five steps are kept; got $s');
      expect(
        kAutoReconnectBudget,
        const Duration(minutes: 3),
        reason: 'item 6: the ladder runs up to 3 minutes from the drop',
      );
    });

    test('the app builds its controller with that schedule', () {
      final RoomController c = defaultRoomControllerFactory();
      addTearDown(c.dispose);
      expect(
        c.autoReconnectDelays,
        kAutoReconnectDelays,
        reason:
            'item 6: defaultRoomControllerFactory must pass '
            'kAutoReconnectDelays; got ${c.autoReconnectDelays}',
      );
      expect(
        c.autoReconnectBudget,
        kAutoReconnectBudget,
        reason: 'item 6: defaultRoomControllerFactory must pass the budget',
      );
    });
  });

  testWidgets('L1 the ladder walks 1, 3, 7, 15, 30 ... 180 s and stops', (
    tester,
  ) async {
    final _World w = _World(tester, 'L1 ladder walk');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advanceTo(100);
      expect(
        find.byKey(_reconnectingKey),
        findsOneWidget,
        reason: w.why(
          'item 6: at 100 s the ladder is still running: the game screen '
          'shows the reconnecting state',
        ),
      );
      expect(
        find.byKey(_reconnectButtonKey),
        findsNothing,
        reason: w.why('item 6: no Reconnect button while a ladder runs'),
      );
      await w.advanceTo(400);
      expect(
        w.rig.attempts,
        _ladderTimes,
        reason: w.why(
          'item 6: attempts expected at ${_ladderTimes.join(', ')} s after '
          'the drop and none after 180 s; got ${w.rig.attempts.join(', ')}',
        ),
      );
      expect(
        find.byKey(_lostCardKey),
        findsOneWidget,
        reason: w.why('item 6: the connection-lost card stays'),
      );
      expect(
        find.byKey(_reconnectButtonKey),
        findsOneWidget,
        reason: w.why('item 6: the card offers Reconnect when the ladder ends'),
      );
      expect(
        find.byKey(_reconnectingKey),
        findsNothing,
        reason: w.why('item 6: no reconnecting line once the ladder ended'),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('L2 no attempt at 179 s or earlier than the schedule says', (
    tester,
  ) async {
    final _World w = _World(tester, 'L2 nothing early');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advanceTo(14);
      expect(
        w.rig.attempts,
        <int>[1, 3, 7],
        reason: w.why(
          'item 6: by 14 s exactly the 1 s, 3 s and 7 s attempts have run; '
          'got ${w.rig.attempts.join(', ')}',
        ),
      );
      await w.advanceTo(29);
      expect(
        w.rig.attempts,
        <int>[1, 3, 7, 15],
        reason: w.why(
          'item 6: the fifth step is 15 s after the fourth (t=30), not '
          'earlier; got ${w.rig.attempts.join(', ')} at 29 s',
        ),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('L3 onAppResumed mid-ladder attempts at once and restarts at '
      '1 s', (tester) async {
    final _World w = _World(tester, 'L3 resumed mid ladder');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advanceTo(100);
      final int before = w.rig.attempts.length;
      w.steps.add('onAppResumed at t=100');
      w.rig.lastController.onAppResumed();
      await tester.pump();
      await tester.pump();
      expect(
        w.rig.attempts.length,
        before + 1,
        reason: w.why(
          'item 6: onAppResumed restarts the ladder at once: one attempt '
          'with no wait; attempts before $before, after '
          '${w.rig.attempts.length}',
        ),
      );
      expect(w.rig.attempts.last, 100, reason: w.why('attempt at once'));
      await w.advanceTo(104);
      expect(
        w.rig.attempts.sublist(before),
        <int>[100, 101, 103],
        reason: w.why(
          'item 6: after the immediate attempt the ladder is the fresh one: '
          'the next attempts are 1 s and 3 s later; got '
          '${w.rig.attempts.sublist(before).join(', ')}',
        ),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('L4 onAppResumed after the ladder ended starts a new one', (
    tester,
  ) async {
    final _World w = _World(tester, 'L4 resumed after the end');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advanceTo(200);
      final int ended = w.rig.attempts.length;
      expect(
        ended,
        _ladderTimes.length,
        reason: w.why(
          'item 6: the ladder made ${w.rig.attempts.length} attempts by 200 s, expected ${_ladderTimes.length}: ${w.rig.attempts.join(', ')}',
        ),
      );
      w.rig.lastController.onAppResumed();
      await tester.pump();
      await tester.pump();
      expect(
        w.rig.attempts.length,
        ended + 1,
        reason: w.why(
          'item 6: onAppResumed after the ladder ended attempts at once',
        ),
      );
      await w.advanceTo(204);
      expect(
        w.rig.attempts.sublist(ended),
        <int>[200, 201, 203],
        reason: w.why(
          'item 6: the new ladder starts at 1 s; got '
          '${w.rig.attempts.sublist(ended).join(', ')}',
        ),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('L5 a successful attempt ends the ladder; a later drop starts '
      'a fresh one at 1 s', (tester) async {
    final _World w = _World(tester, 'L5 success then drop');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advanceTo(40);
      expect(w.rig.attempts, <int>[1, 3, 7, 15, 30]);
      w.rig.failConnects = false;
      await w.advanceTo(45);
      expect(
        w.rig.attempts.last,
        45,
        reason: w.why(
          'item 6: the ladder is still running at 45 s and attempts again; attempts: ${w.rig.attempts.join(', ')}',
        ),
      );
      await w.answerResume();
      expect(
        w.rig.lastController.phase,
        RoomPhase.connected,
        reason: w.why('item 6: a landed attempt reconnects the seat'),
      );
      final int landed = w.rig.attempts.length;
      await w.advanceTo(300);
      expect(
        w.rig.attempts.length,
        landed,
        reason: w.why('item 6: no attempt after the ladder succeeded'),
      );
      expect(find.byKey(_lostCardKey), findsNothing);
      w.rig.failConnects = true;
      final int t0 = w.rig.now;
      w.rig.last.endFromFarSide();
      await tester.pump();
      await tester.pump();
      await w.advanceTo(t0 + 4);
      expect(
        w.rig.attempts.sublist(landed),
        <int>[t0 + 1, t0 + 3],
        reason: w.why(
          'item 6: a drop after a success starts the ladder from 1 s; got '
          '${w.rig.attempts.sublist(landed).join(', ')} (drop at $t0)',
        ),
      );
    } finally {
      await w.finish();
    }
  });

  for (final String refusal in <String>['NO_SUCH_ROOM', 'BAD_SEAT_TOKEN']) {
    testWidgets('L6 a $refusal answer stops the ladder, clears the record and '
        'Home offers no dead game', (tester) async {
      final _World w = _World(tester, 'L6 refusal $refusal');
      await w.mount();
      try {
        await w.createAndPlay();
        await w.expectStored('fixture: the seat is on disk while playing');
        w.rig.failConnects = true;
        await w.dropSocket();
        await w.advanceTo(8);
        w.rig.failConnects = false;
        await w.advanceTo(15);
        expect(
          w.rig.sent('resume'),
          hasLength(1),
          reason: w.why('fixture: the 15 s attempt reaches the server'),
        );
        await w.refuse('resume', refusal);
        final int stopped = w.rig.attempts.length;
        await w.advanceTo(300);
        expect(
          w.rig.attempts.length,
          stopped,
          reason: w.why(
            'item 6: $refusal is not retryable and stops the ladder; '
            'attempts after it: ${w.rig.attempts.sublist(stopped)}',
          ),
        );
        await w.expectNotStored('item 6: the refusal clears the seat record');
        if (find.byKey(_lostLeaveKey).evaluate().isNotEmpty) {
          await w.tap(_lostLeaveKey);
        } else if (find.byKey(_lobbyLeaveKey).evaluate().isNotEmpty) {
          await w.tap(_lobbyLeaveKey);
        }
        await w.settleHome();
        w.expectHomeCurrent();
        w.expectNoRejoin('item 6: the game is gone');
      } finally {
        await w.finish();
      }
    });
  }

  // ---------------------------------------------------------------------
  // item 7: home-rejoin-button
  // ---------------------------------------------------------------------
  testWidgets('J1 after the ladder ended and a walk-off, Rejoin shows and its '
      'tap resumes the same seat', (tester) async {
    final _World w = _World(tester, 'J1 dropped then rejoin');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advanceTo(200);
      await w.walkOffDead();
      w.expectHomeCurrent();
      await w.expectStored('item 7: a lost game keeps the record');
      w.expectRejoinFor(_codeA, 'item 7: a game lost to a dropped socket');
      w.rig.failConnects = false;
      final int from = w.rig.transports.length;
      await w.tap(_rejoinKey);
      final List<String> resumes = w.rig.sent('resume', from: from);
      expect(
        resumes,
        hasLength(1),
        reason: w.why('item 7: the tap sends one resume'),
      );
      expect(
        _dataOf(resumes.single),
        <String, Object?>{'code': _codeA, 'seat_token': _token},
        reason: w.why('item 7: the resume names the same room and seat token'),
      );
      expect(
        w.rig.sent('join_room', from: from),
        isEmpty,
        reason: w.why('item 7: never a join_room'),
      );
      await w.answerResume();
      expect(
        find.byType(GameScreen),
        findsOneWidget,
        reason: w.why('item 7: the answered resume restores the game'),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('J2 Rejoin shows right after a drop, with no wait for the '
      'ladder', (tester) async {
    final _World w = _World(tester, 'J2 dropped, leave at once');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advance(2);
      await w.walkOffDead();
      w.expectHomeCurrent();
      w.expectRejoinFor(_codeA, 'item 7: a drop mid-game, ladder cut short');
    } finally {
      await w.finish();
    }
  });

  testWidgets('J3 a game left by back (live socket, leave not delivered) '
      'still shows Rejoin', (tester) async {
    final _World w = _World(tester, 'J3 left by back');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.last.endFromFarSide();
      await tester.pump();
      await tester.pump();
      await w.walkOffDead();
      w.expectHomeCurrent();
      w.expectRejoinFor(_codeA, 'item 7: left by back with the socket gone');
    } finally {
      await w.finish();
    }
  });

  testWidgets('J4 a finished game shows no Rejoin', (tester) async {
    final _World w = _World(tester, 'J4 finished');
    await w.mount();
    try {
      await w.createAndPlay();
      await w.pushRoom('FINISHED');
      await w.walkOffLive();
      w.expectHomeCurrent();
      await w.expectNotStored('item 7: a finished game leaves no record');
      w.expectNoRejoin('item 7: the room was reported finished');
    } finally {
      await w.finish();
    }
  });

  testWidgets('J5 a finished game whose socket then dropped shows no Rejoin', (
    tester,
  ) async {
    final _World w = _World(tester, 'J5 finished then dropped');
    await w.mount();
    try {
      await w.createAndPlay();
      await w.pushRoom('FINISHED');
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advance(20);
      if (find.byKey(_lostLeaveKey).evaluate().isNotEmpty) {
        await w.walkOffDead();
      } else {
        await w.walkOffLive();
      }
      w.expectHomeCurrent();
      w.expectNoRejoin('item 7: reported finished before the drop');
    } finally {
      await w.finish();
    }
  });

  testWidgets('J6 a record 61 minutes old is not offered', (tester) async {
    final _World w = _World(tester, 'J6 61 minutes');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advance(2);
      await w.walkOffDead();
      w.expectHomeCurrent();
      w.expectRejoinFor(_codeA, 'fixture: the fresh record is offered');
      w.steps.add('clock +61 min');
      w.clock.now = _base.add(const Duration(minutes: 61));
      await w.typeCode(_codeA);
      w.expectNoRejoin('item 7: a record past 60 minutes');
    } finally {
      await w.finish();
    }
  });

  testWidgets('J7 a record 59 minutes old is still offered and resumes', (
    tester,
  ) async {
    final _World w = _World(tester, 'J7 59 minutes');
    await w.mount();
    try {
      await w.createAndPlay();
      w.rig.failConnects = true;
      await w.dropSocket();
      await w.advance(2);
      await w.walkOffDead();
      w.steps.add('clock +59 min');
      w.clock.now = _base.add(const Duration(minutes: 59));
      w.rig.failConnects = false;
      await w.typeCode(_codeA);
      w.expectRejoinFor(_codeA, 'item 7: a record under 60 minutes');
      final int from = w.rig.transports.length;
      await w.tap(_joinKey);
      expect(
        w.rig.sent('resume', from: from),
        hasLength(1),
        reason: w.why('item 7: the typed code resumes the held seat'),
      );
    } finally {
      await w.finish();
    }
  });

  // ---------------------------------------------------------------------
  // item 5: ALREADY_IN_ROOM
  // ---------------------------------------------------------------------
  testWidgets('N1 a create refused ALREADY_IN_ROOM for the room of the stored '
      'record resumes at once with that token', (tester) async {
    _seedRecord(_codeA);
    final _World w = _World(tester, 'N1 create refused, record matches');
    await w.mount();
    try {
      await enterName(tester, 'Player');
      await tester.ensureVisible(find.byKey(_createKey));
      await tapCreateRoom(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        w.rig.sent('create_room'),
        hasLength(1),
        reason: w.why('fixture: one create_room'),
      );
      await w.refuse(
        'create_room',
        'ALREADY_IN_ROOM',
        extra: <String, Object?>{'room': _codeA},
      );
      final List<String> resumes = w.rig.sent('resume');
      expect(
        resumes,
        hasLength(1),
        reason: w.why(
          'item 5: the stored record names $_codeA: resume at once, with no '
          'tap; resumes sent: ${resumes.length}',
        ),
      );
      expect(_dataOf(resumes.single), <String, Object?>{
        'code': _codeA,
        'seat_token': _token,
      }, reason: w.why('item 5: the resume carries the stored token'));
      expect(
        w.rig.sent('create_room'),
        hasLength(1),
        reason: w.why('item 4: ALREADY_IN_ROOM is not retried'),
      );
      expect(
        find.text(_alreadyEn),
        findsNothing,
        reason: w.why('item 5: with a matching record there is no home line'),
      );
      await w.answerResume();
      expect(
        find.byType(GameScreen),
        findsOneWidget,
        reason: w.why('item 5: the seat is restored'),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('N2 a typed join of another room refused ALREADY_IN_ROOM for '
      'the stored record resumes it', (tester) async {
    _seedRecord(_codeA);
    final _World w = _World(tester, 'N2 join refused, record matches');
    await w.mount();
    try {
      await w.typeCode(_codeB);
      await w.tap(_joinKey);
      expect(
        w.rig.sent('join_room'),
        hasLength(1),
        reason: w.why('fixture: one join_room for $_codeB'),
      );
      await w.refuse(
        'join_room',
        'ALREADY_IN_ROOM',
        extra: <String, Object?>{'room': _codeA},
      );
      final List<String> resumes = w.rig.sent('resume');
      expect(
        resumes,
        hasLength(1),
        reason: w.why('item 5: the room named is the stored one: resume it'),
      );
      expect(_dataOf(resumes.single), <String, Object?>{
        'code': _codeA,
        'seat_token': _token,
      }, reason: w.why('item 5: stored code and token, verbatim'));
      expect(
        w.rig.sent('join_room'),
        hasLength(1),
        reason: w.why('item 4: no second join_room'),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('N3 with no stored record Home shows the line and nothing '
      'else', (tester) async {
    final _World w = _World(tester, 'N3 create refused, no record');
    await w.mount();
    try {
      await enterName(tester, 'Player');
      await tester.ensureVisible(find.byKey(_createKey));
      await tapCreateRoom(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await w.refuse(
        'create_room',
        'ALREADY_IN_ROOM',
        extra: <String, Object?>{'room': _codeA},
      );
      await _pumpBounded(tester);
      expect(
        find.text(_alreadyEn),
        findsWidgets,
        reason: w.why('item 5: Home shows "$_alreadyEn"'),
      );
      expect(
        w.rig.sent('resume'),
        isEmpty,
        reason: w.why('item 5: no record, so no resume'),
      );
      expect(
        w.rig.sent('join_room'),
        isEmpty,
        reason: w.why('item 5: nothing else is sent'),
      );
      expect(
        find.byType(GameScreen),
        findsNothing,
        reason: w.why('item 5: no new screen'),
      );
      w.expectHomeCurrent();
      w.expectNoRejoin('item 5: there is no seat to offer');
      expect(
        w.rig.sent('create_room'),
        hasLength(1),
        reason: w.why('item 4: the same request is not repeated'),
      );
      await w.advance(60);
      expect(
        w.rig.sent('create_room'),
        hasLength(1),
        reason: w.why('item 4: still one create_room a minute later'),
      );
    } finally {
      await w.finish();
    }
  });

  testWidgets('N4 a record for a different room than the one named is not '
      'resumed: the line only', (tester) async {
    _seedRecord(_codeB);
    final _World w = _World(tester, 'N4 record names another room');
    await w.mount();
    try {
      await enterName(tester, 'Player');
      await tester.ensureVisible(find.byKey(_createKey));
      await tapCreateRoom(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await w.refuse(
        'create_room',
        'ALREADY_IN_ROOM',
        extra: <String, Object?>{'room': _codeA},
      );
      await _pumpBounded(tester);
      expect(
        w.rig.sent('resume'),
        isEmpty,
        reason: w.why(
          'item 5: the server says the install is in $_codeA, the record '
          'is for $_codeB: no resume of a room the error did not name',
        ),
      );
      expect(
        find.text(_alreadyEn),
        findsWidgets,
        reason: w.why('item 5: the home line is shown'),
      );
    } finally {
      await w.finish();
    }
  });
}
