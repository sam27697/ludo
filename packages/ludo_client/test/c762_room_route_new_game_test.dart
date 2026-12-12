// Spec tests for RoomRoute's `newGame` flag (order 762): a route opened onto a
// room that is already PLAYING because a new game just started (a computer
// game started behind the waiting window) tells the GameScreen it mounts
// `fromLobby: true`, so the entrance plays. Without the flag, a mount onto a
// game in progress (a resume) asks for nothing.
//
// Harness idiom copied from room_route_test.dart: a real RoomController over
// a FakeTransport, bounded tester.pump() only (never pumpAndSettle or
// pumpEventQueue), and the controller disposed in the test body.
//
// Scenario names for reproduction: c762 case 1, case 2, case 3.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/room_route.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://example.test/ws';

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'srv-id-${_serverIdSeq.toString().padLeft(6, '0')}';
}

String _idOf(String sentText) =>
    (jsonDecode(sentText) as Map<String, Object?>)['id']! as String;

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

Map<String, Object?> _roomJson() => <String, Object?>{
  'code': 'ABC234',
  'state': 'LOBBY',
  'host_seat': 0,
  'players': 4,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': <Map<String, Object?>>[
    <String, Object?>{
      'seat': 0,
      'name': 'Sam',
      'connected': true,
      'tokens': <int>[-1, -1, -1, -1],
      'client_seed': null,
      'seed_origin': null,
    },
  ],
  'turn': null,
  'winner': null,
  'seq': 1,
};

class _Connector {
  final List<FakeTransport> _queue = <FakeTransport>[];

  void enqueue(FakeTransport transport) => _queue.add(transport);

  Future<WireTransport> call(Uri url) async {
    if (_queue.isEmpty) {
      throw StateError('_Connector: no transport queued for $url');
    }
    return _queue.removeAt(0);
  }
}

Widget _harness(Widget child) => MaterialApp(
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: child,
);

RoomRoute _route(RoomController controller, {required bool newGame}) {
  // The default-argument case must exercise the real default, so the flag is
  // only passed when true.
  return newGame
      ? RoomRoute(
          controller: controller,
          action: LobbyAction.create,
          playerName: 'Sam',
          newGame: true,
        )
      : RoomRoute(
          controller: controller,
          action: LobbyAction.create,
          playerName: 'Sam',
        );
}

/// Drives a controller through create_room to a LOBBY room, mounting a
/// throwaway route to issue the request, and returns once connected.
Future<void> _connectLobby(
  WidgetTester tester,
  RoomController controller,
  FakeTransport transport,
) async {
  await tester.pumpWidget(_harness(_route(controller, newGame: false)));
  await tester.pump();
  expect(
    transport.sentRaw,
    isNotEmpty,
    reason: 'scenario setup: expected a create_room request on the wire',
  );
  final requestId = _idOf(transport.sentRaw.last);
  transport.pushText(
    _frame(
      type: 'seat_assigned',
      data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
    ),
  );
  transport.pushText(_frame(type: 'room', re: requestId, data: _roomJson()));
  await tester.pump();
  await tester.pump();
  expect(controller.room?.state, RoomState.lobby, reason: 'setup: lobby');
}

Future<void> _pushGameStarted(
  WidgetTester tester,
  FakeTransport transport,
) async {
  transport.pushText(
    _frame(
      type: 'game_started',
      data: <String, Object?>{
        'turn': 0,
        'game_id': 'g' * 16,
        'client_seeds': '0:seed',
        'seq': 2,
      },
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('c762 case 1: newGame true over an already PLAYING room mounts '
      'GameScreen with fromLobby true', (tester) async {
    final connector = _Connector();
    final transport = FakeTransport();
    connector.enqueue(transport);
    final controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: connector.call,
    );
    await _connectLobby(tester, controller, transport);
    await _pushGameStarted(tester, transport);
    expect(controller.room?.state, RoomState.playing, reason: 'setup');

    // Drop the setup route entirely, then open a fresh route on the
    // already-playing room.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_harness(_route(controller, newGame: true)));
    await tester.pump();

    expect(
      find.byType(GameScreen),
      findsOneWidget,
      reason: 'case 1: expected GameScreen for a PLAYING room at mount',
    );
    expect(
      find.byType(LobbyScreen),
      findsNothing,
      reason: 'case 1: LobbyScreen must not show over a PLAYING room',
    );
    expect(
      tester.widget<GameScreen>(find.byType(GameScreen)).fromLobby,
      isTrue,
      reason:
          'case 1: RoomRoute(newGame: true) over a PLAYING room must hand '
          'GameScreen fromLobby: true; got false',
    );

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('c762 case 2: default newGame over an already PLAYING room '
      'mounts GameScreen with fromLobby false', (tester) async {
    final connector = _Connector();
    final transport = FakeTransport();
    connector.enqueue(transport);
    final controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: connector.call,
    );
    await _connectLobby(tester, controller, transport);
    await _pushGameStarted(tester, transport);
    expect(controller.room?.state, RoomState.playing, reason: 'setup');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_harness(_route(controller, newGame: false)));
    await tester.pump();

    expect(
      find.byType(GameScreen),
      findsOneWidget,
      reason: 'case 2: expected GameScreen for a PLAYING room at mount',
    );
    expect(
      tester.widget<GameScreen>(find.byType(GameScreen)).fromLobby,
      isFalse,
      reason:
          'case 2: a mount onto a game in progress without newGame must '
          'hand GameScreen fromLobby: false; got true',
    );

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('c762 case 3: newGame true with the room in LOBBY at mount '
      'shows the lobby, then GameScreen fromLobby true on game_started', (
    tester,
  ) async {
    final connector = _Connector();
    final transport = FakeTransport();
    connector.enqueue(transport);
    final controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: connector.call,
    );
    await _connectLobby(tester, controller, transport);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_harness(_route(controller, newGame: true)));
    await tester.pump();

    expect(
      find.byType(LobbyScreen),
      findsOneWidget,
      reason: 'case 3: LOBBY at mount must show LobbyScreen even with newGame',
    );
    expect(
      find.byType(GameScreen),
      findsNothing,
      reason: 'case 3: no game yet',
    );

    await _pushGameStarted(tester, transport);

    expect(
      find.byType(GameScreen),
      findsOneWidget,
      reason: 'case 3: game_started must swap in GameScreen',
    );
    expect(
      tester.widget<GameScreen>(find.byType(GameScreen)).fromLobby,
      isTrue,
      reason:
          'case 3: lobby then game_started must hand GameScreen '
          'fromLobby: true; got false',
    );

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
}
