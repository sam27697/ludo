// Order 743t: a rematch lobby that is about to close, or has closed, seen from
// the game screen. Written from the decision of
// work/ludo/orders/743-rematch-lobby-closed.md (points 1 and 2) and
// docs/PROTOCOL.md section 38 items 1 to 5 and section 37, never from the
// implementation.
//
// A rematch lobby (room LOBBY with a `rematch` block) is drawn by GameScreen,
// the end card with its ready chips. The lobby route is not mounted, so
// GameScreen itself must show the closing banner in the last two minutes and
// the closed card once the lobby timed out.
//
// Real GameScreen, pushed as a route so a pop result is observable, over a
// real RoomController on a FakeTransport. The road is the one
// test/c605_rematch_join_test.dart takes: a PLAYING room, game_over, then a
// `room` push with a rematch block. `lobby_closing` and `room_closed
// {reason: lobby_timeout}` are pushed as frames. Nothing is random, so the
// scenario name is the seed. Replay one case with:
//   flutter test test/c743_rematch_lobby_closed_test.dart \
//     --plain-name '<scenario>'
// Every failure names the scenario and carries the frames pushed and the
// pumps made so far.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://c743-rematch-lobby-closed.invalid/ws';
const String _roomCode = 'K7M2QP';
const String _verifyUrl = 'https://provefair.app/v/c743-rematch-lobby-closed';

const Key _bannerKey = Key('lobby-closing-banner');
const Key _bannerNewRoom = Key('lobby-closing-new-room');
const Key _bannerJoinAnother = Key('lobby-closing-join-another');
const Key _closedView = Key('room-closed-view');
const Key _closedNewRoom = Key('room-closed-new-room');
const Key _closedJoinAnother = Key('room-closed-join-another');
const String _connectionLost = 'Connection lost.';

/// Bound of [_Rig.awaitRequest]: 500 turns of at least 10 ms real time each.
const int _requestTurns = 500;

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'c743-id-${_serverIdSeq.toString().padLeft(6, '0')}';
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

Map<String, Object?> _seatJson(int seat, String name) => <String, Object?>{
  'seat': seat,
  'name': name,
  'connected': true,
  'tokens': const <int>[-1, -1, -1, -1],
  'client_seed': null,
  'seed_origin': null,
};

/// A PLAYING room, or (with [rematchBy]) the section 16.2 rematch LOBBY that
/// follows its end: new chain, no game, no turn, `rematch {by, ready: [by]}`.
Map<String, Object?> _roomJson({
  required int seq,
  int? rematchBy,
  bool open = false,
}) {
  final bool lobby = rematchBy != null;
  return <String, Object?>{
    'code': _roomCode,
    'state': lobby ? 'LOBBY' : 'PLAYING',
    'host_seat': 0,
    'players': 4,
    'rules': <String, Object?>{
      'blocks': true,
      'capture_bonus': true,
      'turn_seconds': 45,
    },
    'chain_commit': (lobby ? 'b' : 'a') * 64,
    'chain_index': lobby ? 1 : 0,
    'game_id': lobby ? null : '7f3a9c1e5b2d4068',
    'client_seeds': lobby ? null : '0:sam-seed|1:bob-seed',
    'seats': <Map<String, Object?>>[_seatJson(0, 'Sam'), _seatJson(1, 'Bob')],
    'turn': lobby
        ? null
        : <String, Object?>{
            'seat': 0,
            'phase': 'await_roll',
            'deadline_ms': 45000,
            'k': 0,
          },
    'winner': null,
    'seq': seq,
    'open': open,
    if (lobby)
      'rematch': <String, Object?>{
        'by': rematchBy,
        'ready': <int>[rematchBy],
      },
  };
}

class _Connector {
  final List<FakeTransport> queue = <FakeTransport>[];
  Future<WireTransport> call(Uri url) async {
    if (queue.isEmpty) {
      throw StateError('_Connector: no transport queued for $url');
    }
    return queue.removeAt(0);
  }
}

class _Silent implements FeedbackService {
  @override
  void play(FeedbackCue cue) {}
}

/// One mounted GameScreen with its replay log.
class _Rig {
  _Rig({
    required this.name,
    required this.tester,
    required this.controller,
    required this.transport,
    required this.popped,
  });

  final String name;
  final WidgetTester tester;
  final RoomController controller;
  final FakeTransport transport;

  /// Completes with what the GameScreen route popped with.
  final Completer<GameScreenResult?> popped;
  final List<String> steps = <String>[];
  final Set<String> _answered = <String>{};
  int seq = 1;

  String get why =>
      'scenario "$name"; steps so far: ${steps.join(' | ')}; phase='
      '${controller.phase}; lobbyClosesAt=${controller.lobbyClosesAt}; '
      'lobbyTimedOut=${controller.lobbyTimedOut}. reproduce: flutter test '
      "test/c743_rematch_lobby_closed_test.dart --plain-name '$name'";

  Future<void> pump([int ms = 0]) async {
    steps.add('pump ${ms}ms');
    await tester.pump(Duration(milliseconds: ms));
  }

  /// Waits for the client to put a request on the wire and returns its id.
  /// Real event-loop turns plus a pump, repeated until the request is in
  /// [FakeTransport.sentRaw]; fails by name after [_requestTurns] turns.
  Future<String> awaitRequest(String wantType) async {
    for (int turn = 0; turn < _requestTurns; turn++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
      for (final String raw in transport.sentRaw) {
        if (_typeOf(raw) == wantType) {
          steps.add('request $wantType seen after ${turn + 1} turn(s)');
          return _idOf(raw);
        }
      }
      // Real time for the connect future to resolve on a loaded machine.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail(
      'the client never sent a "$wantType" request within $_requestTurns '
      'turns (about ${_requestTurns * 10} ms real time); sent so far: '
      '${transport.sentRaw.map(_typeOf).toList()}. $why',
    );
  }

  Future<void> settle(int ms) async {
    int left = ms;
    while (left > 0) {
      final int step = left > 250 ? 250 : left;
      await pump(step);
      left -= step;
    }
    await pump();
  }

  Future<void> push(String type, Map<String, Object?> data) async {
    steps.add('push $type ${jsonEncode(data)}');
    transport.pushText(_frame(type: type, data: data));
    await tester.pump();
    await tester.pump();
  }

  Future<void> pushRoom(Map<String, Object?> room) async {
    steps.add('push room ${room['state']} seq ${room['seq']}');
    transport.pushText(_frame(type: 'room', data: room));
    await tester.pump();
    await tester.pump();
  }

  Future<void> closing(int seconds) =>
      push('lobby_closing', <String, Object?>{'closes_in_s': seconds});

  Future<void> lobbyTimeout() =>
      push('room_closed', <String, Object?>{'reason': 'lobby_timeout'});

  /// Ends the link from the far side, as a dropped socket does.
  Future<void> dropSocket() async {
    steps.add('socket ends from far side');
    transport.endFromFarSide();
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
    await tester.pump();
  }

  /// A finished room with no transcript asks for game_log; refuse it so the
  /// end card settles.
  Future<void> refuseGameLogs() async {
    for (final String raw in List<String>.of(transport.sentRaw)) {
      if (_typeOf(raw) == 'game_log' && _answered.add(_idOf(raw))) {
        steps.add('refuse game_log ${_idOf(raw)}');
        transport.pushText(
          _frame(
            type: 'error',
            re: _idOf(raw),
            data: <String, Object?>{
              'code': 'RATE_LIMITED',
              'message': 'game_log',
            },
          ),
        );
      }
    }
    await tester.pump();
    await tester.pump();
  }
}

typedef _Body = Future<void> Function(_Rig rig);

/// Opens a room as host or guest, mounts GameScreen as a pushed route, and,
/// when [rematchLobby], plays to game_over and opens a rematch lobby asked by
/// seat 0. With [rematchLobby] false the room stays PLAYING. Then runs [body].
Future<void> _scenario(
  WidgetTester tester,
  String name,
  _Body body, {
  bool host = true,
  bool open = false,
  bool rematchLobby = true,
  Locale locale = const Locale('en'),
  List<Duration> reconnectDelays = const <Duration>[],
}) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final SemanticsHandle semantics = tester.ensureSemantics();

  final _Connector connector = _Connector();
  final FakeTransport transport = FakeTransport();
  connector.queue.add(transport);
  final RoomController controller = RoomController(
    serverUrl: Uri.parse(_testUrl),
    connect: connector.call,
    autoReconnectDelays: reconnectDelays,
  );
  final Completer<GameScreenResult?> popped = Completer<GameScreenResult?>();
  final _Rig rig = _Rig(
    name: name,
    tester: tester,
    controller: controller,
    transport: transport,
    popped: popped,
  );
  try {
    final Future<void> opened = host
        ? controller.createRoom(name: 'Sam', players: 4)
        : controller.joinRoom(code: _roomCode, name: 'Bob');
    final String requestId = await rig.awaitRequest(
      host ? 'create_room' : 'join_room',
    );
    transport.pushText(
      _frame(
        type: 'seat_assigned',
        data: <String, Object?>{
          'seat': host ? 0 : 1,
          'seat_token': 'tok-c743-001',
        },
      ),
    );
    transport.pushText(
      _frame(
        type: 'room',
        re: requestId,
        data: _roomJson(seq: 1, open: open),
      ),
    );
    await opened;

    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: buildAppTheme(),
        supportedLocales: appSupportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: FeedbackScope(
          settings: FeedbackSettings.forTest(),
          service: _Silent(),
          child: Builder(
            builder: (BuildContext context) => Scaffold(
              body: TextButton(
                key: const Key('c743-open-game'),
                onPressed: () async {
                  final GameScreenResult? result = await Navigator.of(context)
                      .push<GameScreenResult>(
                        MaterialPageRoute<GameScreenResult>(
                          builder: (BuildContext _) =>
                              GameScreen(controller: controller),
                        ),
                      );
                  if (!popped.isCompleted) {
                    popped.complete(result);
                  }
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('c743-open-game')));
    await tester.pump();
    await rig.settle(500);
    expect(
      find.byType(GameScreen),
      findsOneWidget,
      reason: 'fixture: GameScreen not mounted. ${rig.why}',
    );

    if (rematchLobby) {
      rig.seq += 1;
      await rig.push('game_over', <String, Object?>{
        'winner': 1,
        'verify_url': _verifyUrl,
        'seq': rig.seq,
      });
      expect(
        controller.room?.state,
        RoomState.finished,
        reason: 'fixture: game_over must finish the room. ${rig.why}',
      );
      await rig.settle(kEndCardHoldLimit.inMilliseconds + 300);
      await rig.refuseGameLogs();
      rig.seq += 1;
      await rig.pushRoom(_roomJson(seq: rig.seq, rematchBy: 0, open: open));
      await rig.settle(1500);
      expect(
        controller.room?.state,
        RoomState.lobby,
        reason: 'fixture: the rematch lobby is the live room. ${rig.why}',
      );
      expect(
        controller.room?.rematch,
        isNotNull,
        reason: 'fixture: the rematch block was applied. ${rig.why}',
      );
      expect(
        controller.room?.open,
        open,
        reason: 'fixture: room.open must be $open. ${rig.why}',
      );
      expect(
        find.byKey(
          host
              ? const Key('end-card-ready-0')
              : const Key('end-card-rematch-ask'),
        ),
        findsOneWidget,
        reason: 'fixture: the end card shows its rematch row. ${rig.why}',
      );
    }
    await body(rig);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    controller.dispose();
    semantics.dispose();
  }
}

/// Taps [key] and expects the GameScreen route to pop with [expected].
Future<void> _expectTapPops(
  WidgetTester tester,
  _Rig rig,
  Key key,
  GameScreenResult expected,
) async {
  rig.steps.add('tap $key');
  await tester.ensureVisible(find.byKey(key));
  await tester.tap(find.byKey(key));
  await tester.pump();
  await rig.settle(600);
  expect(
    rig.popped.isCompleted,
    isTrue,
    reason: 'tapping $key must pop the route; it did not. ${rig.why}',
  );
  expect(
    await rig.popped.future,
    expected,
    reason: 'tapping $key must pop with $expected. ${rig.why}',
  );
}

void _expectBannerInView(WidgetTester tester, _Rig rig) {
  final Rect box = tester.getRect(find.byKey(_bannerKey));
  const Rect view = Rect.fromLTWH(0, 0, 360, 640);
  expect(
    view.contains(box.topLeft) && view.contains(box.bottomRight),
    isTrue,
    reason:
        'the banner must be in view without scrolling at 360x640; it sits at '
        '$box. ${rig.why}',
  );
}

void main() {
  // A typed-code join waits for the install id, which lives in
  // SharedPreferences: without a mock store the guest's join never leaves.
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('A. rematch lobby, host, lobby_closing', () {
    for (final bool open in <bool>[false, true]) {
      final String tag = open ? 'open room' : 'closed room';
      testWidgets('banner with new-room only, tap pops [$tag]', (
        WidgetTester tester,
      ) async {
        await _scenario(tester, 'A host banner $tag', open: open, (
          _Rig rig,
        ) async {
          await rig.closing(120);
          expect(
            find.byKey(_bannerKey),
            findsOneWidget,
            reason:
                'expected lobby-closing-banner once on the rematch end card '
                'after lobby_closing 120; found none. ${rig.why}',
          );
          expect(
            find.byKey(_bannerNewRoom),
            findsOneWidget,
            reason: 'host must see lobby-closing-new-room. ${rig.why}',
          );
          expect(
            find.byKey(_bannerJoinAnother),
            findsNothing,
            reason: 'host must not see join-another. ${rig.why}',
          );
          _expectBannerInView(tester, rig);
          await _expectTapPops(
            tester,
            rig,
            _bannerNewRoom,
            open
                ? GameScreenResult.lobbyNewOpenRoom
                : GameScreenResult.lobbyNewRoom,
          );
        });
      });
    }
  });

  group('B. rematch lobby, guest, lobby_closing', () {
    testWidgets('banner with join-another only, tap pops', (
      WidgetTester tester,
    ) async {
      await _scenario(tester, 'B guest banner', host: false, (_Rig rig) async {
        await rig.closing(120);
        expect(
          find.byKey(_bannerKey),
          findsOneWidget,
          reason:
              'expected lobby-closing-banner once on the rematch end card '
              'after lobby_closing 120; found none. ${rig.why}',
        );
        expect(
          find.byKey(_bannerJoinAnother),
          findsOneWidget,
          reason: 'guest must see lobby-closing-join-another. ${rig.why}',
        );
        expect(
          find.byKey(_bannerNewRoom),
          findsNothing,
          reason: 'guest must not see new-room. ${rig.why}',
        );
        _expectBannerInView(tester, rig);
        await _expectTapPops(
          tester,
          rig,
          _bannerJoinAnother,
          GameScreenResult.lobbyJoinAnother,
        );
      });
    });
  });

  group('C. rematch lobby before any lobby_closing', () {
    for (final bool host in <bool>[true, false]) {
      final String who = host ? 'host' : 'guest';
      testWidgets('no banner for the $who', (WidgetTester tester) async {
        await _scenario(tester, 'C no banner $who', host: host, (
          _Rig rig,
        ) async {
          await rig.settle(1000);
          expect(
            find.byKey(_bannerKey),
            findsNothing,
            reason: 'a banner is drawn before any lobby_closing. ${rig.why}',
          );
          expect(find.byKey(_closedView), findsNothing, reason: rig.why);
        });
      });
    }
  });

  group('D. rematch lobby, room_closed lobby_timeout', () {
    for (final bool host in <bool>[true, false]) {
      final String who = host ? 'host' : 'guest';
      testWidgets('closed card replaces the end card for the $who', (
        WidgetTester tester,
      ) async {
        await _scenario(tester, 'D closed card $who', host: host, (
          _Rig rig,
        ) async {
          await rig.closing(2);
          await rig.lobbyTimeout();
          await rig.settle(1000);
          expect(
            find.byKey(_closedView),
            findsOneWidget,
            reason:
                'expected room-closed-view after room_closed lobby_timeout on '
                'the rematch end card; found none. ${rig.why}',
          );
          for (final Key chip in const <Key>[
            Key('end-card-ready-0'),
            Key('end-card-ready-1'),
            Key('end-card-rematch-ask'),
          ]) {
            expect(
              find.byKey(chip, skipOffstage: false),
              findsNothing,
              reason: 'the end card row $chip is still built. ${rig.why}',
            );
          }
          expect(
            find.text(_connectionLost),
            findsNothing,
            reason:
                'the closed card must never say "$_connectionLost". '
                '${rig.why}',
          );
          await _expectTapPops(
            tester,
            rig,
            _closedJoinAnother,
            GameScreenResult.lobbyJoinAnother,
          );
        });
      });

      testWidgets('closed card new-room action for the $who', (
        WidgetTester tester,
      ) async {
        await _scenario(tester, 'D closed new room $who', host: host, (
          _Rig rig,
        ) async {
          await rig.lobbyTimeout();
          await rig.settle(1000);
          expect(
            find.byKey(_closedView),
            findsOneWidget,
            reason: 'expected room-closed-view; found none. ${rig.why}',
          );
          await _expectTapPops(
            tester,
            rig,
            _closedNewRoom,
            GameScreenResult.lobbyNewRoom,
          );
        });
      });
    }

    testWidgets('closed card new-room on an open room pops the open result', (
      WidgetTester tester,
    ) async {
      await _scenario(tester, 'D closed new room open', open: true, (
        _Rig rig,
      ) async {
        await rig.lobbyTimeout();
        await rig.settle(1000);
        expect(
          find.byKey(_closedView),
          findsOneWidget,
          reason: 'expected room-closed-view; found none. ${rig.why}',
        );
        await _expectTapPops(
          tester,
          rig,
          _closedNewRoom,
          GameScreenResult.lobbyNewOpenRoom,
        );
      });
    });
  });

  group('E. closed card survives the socket closing', () {
    for (final bool host in <bool>[true, false]) {
      final String who = host ? 'host' : 'guest';
      testWidgets('still the closed card, never connection lost, $who', (
        WidgetTester tester,
      ) async {
        await _scenario(tester, 'E socket closes $who', host: host, (
          _Rig rig,
        ) async {
          await rig.lobbyTimeout();
          await rig.settle(500);
          await rig.dropSocket();
          await rig.settle(1500);
          expect(
            find.byKey(_closedView),
            findsOneWidget,
            reason:
                'expected room-closed-view after the socket closed; found '
                'none. ${rig.why}',
          );
          expect(
            find.text(_connectionLost),
            findsNothing,
            reason:
                '"$_connectionLost" is shown over the closed card. '
                '${rig.why}',
          );
        });
      });
    }
  });

  group('F. closed card in Arabic', () {
    testWidgets('room-closed-view is drawn right to left', (
      WidgetTester tester,
    ) async {
      await _scenario(
        tester,
        'F arabic closed card',
        locale: const Locale('ar'),
        (_Rig rig) async {
          await rig.lobbyTimeout();
          await rig.settle(1000);
          expect(
            find.byKey(_closedView),
            findsOneWidget,
            reason: 'expected room-closed-view in ar; found none. ${rig.why}',
          );
          expect(
            Directionality.of(tester.element(find.byKey(_closedView))),
            TextDirection.rtl,
            reason: 'the closed card must be right to left in ar. ${rig.why}',
          );
        },
      );
    });
  });

  group('G. the existing connection-lost path is kept', () {
    testWidgets('a playing room with a dropped socket shows connection lost', (
      WidgetTester tester,
    ) async {
      await _scenario(tester, 'G playing, socket dropped', rematchLobby: false, (
        _Rig rig,
      ) async {
        expect(
          find.byKey(_bannerKey),
          findsNothing,
          reason: 'no lobby_closing was sent. ${rig.why}',
        );
        await rig.dropSocket();
        await rig.settle(1500);
        expect(
          find.text(_connectionLost),
          findsWidgets,
          reason:
              'a playing room whose socket dropped must show "$_connectionLost"; '
              'found none. ${rig.why}',
        );
        expect(
          find.byKey(_closedView),
          findsNothing,
          reason:
              'the closed card must not appear without lobby_timeout. '
              '${rig.why}',
        );
      });
    });
  });
}
