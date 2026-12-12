// Proof for order 762 item X259: after "Play the computer" the waiting window
// stays up until the room leaves LOBBY, so the player never sees the lobby
// or a Start game button for a game that starts by itself.
//
// Written from the order and docs/PROTOCOL.md section 45 (a computer game
// that awaits the player's seed: seat_assigned, then room in LOBBY with every
// seat filled, then game_started and the first turn once the seed is in).
//
//  A. game_started is held back: the window stays, no LobbyScreen, no Start
//     game button; when it arrives the board is shown and the lobby never was.
//  B. game_started never arrives: after 4 s on the test clock the lobby route
//     takes over, so nobody is stuck behind the window.
//  C. the socket drops while held: the lobby route takes over at once.
//  D. a seat found from the matchmaking line still closes the window at once.
//
// Every row runs in English and Arabic at 320x640 and at 412x915 over a real
// HomeScreen on the project's fake transport. A failure names the variant,
// the row and the command that reruns it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/lobby_screen.dart';

import 'net/fake_transport.dart';
import 'support/c701_harness.dart';
import 'support/home_flow.dart';

const String _file = 'c762_computer_start_hold_test.dart';

const Key _startKey = Key('lobby-start-button');
const Key _startPresentKey = Key('lobby-start-with-present-button');

void row(String name, Future<void> Function(C701Rig rig) body) {
  for (final C701Variant v in kVariants) {
    final String full = '${v.id}: $name';
    testWidgets(full, (WidgetTester tester) async {
      final C701Rig rig = C701Rig(tester, v, file: _file, row: full);
      await runRow(rig, () => body(rig));
    });
  }
}

/// A full two-seat room in LOBBY, the way a computer game with `await_seed`
/// answers: this player at seat 0, the computer at seat 1.
Map<String, Object?> _computerRoom(C701Rig r) {
  final Map<String, Object?> room = r.roomJson(
    players: 2,
    open: false,
    mySeat: 0,
  );
  room['seats'] = <Map<String, Object?>>[
    r.seatJson(0, r.defaultName),
    r.seatJson(1, 'Bot'),
  ];
  return room;
}

/// Home, the waiting window, the computer choice, and 2 players picked, up to
/// the point where the server has answered `play_computer` with the seat and
/// the room in LOBBY. Nothing after that has been delivered.
Future<void> _computerSeated(C701Rig r) async {
  await r.mount();
  await r.typeName();
  await r.enterQueue();
  await r.pushQueued(1, re: r.idOfLast('find_game'));
  await r.tap(find.byKey(queueVsComputerKey), what: 'queue-vs-computer');
  await pumpUntilAtRest(
    r.tester,
    find.byKey(vsComputerTwoKey),
    what: 'vs-computer-2. ${r.repro}',
  );
  await r.tap(find.byKey(vsComputerTwoKey), what: 'vs-computer-2');
  await r.waitUntil(
    () => r.sent('play_computer').isNotEmpty,
    'a play_computer after vs-computer-2',
  );
  await r.push('seat_assigned', <String, Object?>{
    'seat': 0,
    'seat_token': 'tok-c762-001',
  });
  await r.push('room', _computerRoom(r), re: r.idOfLast('play_computer'));
}

bool _lobbyUp() => find.byType(LobbyScreen).evaluate().isNotEmpty;

bool _startUp() =>
    find.byKey(_startKey).evaluate().isNotEmpty ||
    find.byKey(_startPresentKey).evaluate().isNotEmpty;

/// Expects the window up and neither the lobby nor a Start button built.
void _expectHeld(C701Rig r, String when) {
  expect(
    find.byKey(queueSheetKey),
    findsOneWidget,
    reason:
        'expected the waiting window to stay up $when (room in LOBBY after '
        'play_computer). ${r.repro}',
  );
  expect(
    find.byType(LobbyScreen),
    findsNothing,
    reason:
        'expected no LobbyScreen $when, but the lobby is on screen. '
        '${r.repro}',
  );
  expect(
    _startUp(),
    isFalse,
    reason: 'expected no Start game button $when, but one is built. ${r.repro}',
  );
  expect(
    find.text(r.loc.lobbyStartButton),
    findsNothing,
    reason: 'expected no "${r.loc.lobbyStartButton}" text $when. ${r.repro}',
  );
}

/// Waits out the window's exit animation, then expects it gone.
Future<void> _expectWindowGone(C701Rig r, String when) => pumpUntilGone(
  r.tester,
  find.byKey(queueSheetKey),
  what: 'the waiting window to close $when. ${r.repro}',
);

/// Pumps [total] in 100 ms steps and fails the moment the lobby or a Start
/// button is built, so a flash between two checks cannot slip through.
Future<void> _pumpHeld(C701Rig r, Duration total, String when) async {
  final int steps = total.inMilliseconds ~/ 100;
  for (int i = 0; i < steps; i++) {
    await r.tester.pump(const Duration(milliseconds: 100));
    expect(
      _lobbyUp() || _startUp(),
      isFalse,
      reason:
          'the lobby or a Start game button was built ${(i + 1) * 100} ms '
          '$when. ${r.repro}',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('A: game_started held back, then delivered', () {
    row('the window holds, then the board, never the lobby', (C701Rig r) async {
      await _computerSeated(r);
      _expectHeld(r, 'right after the room answered');
      await _pumpHeld(r, const Duration(milliseconds: 2500), 'while held');
      _expectHeld(r, 'after 2.5 s without game_started');

      final FakeTransport t = r.transport;
      await r.push('game_started', <String, Object?>{
        'turn': 0,
        'game_id': '0123456789abcdef',
        'client_seeds': '0:seed-a|1:seed-b',
        'seq': 2,
      }, on: t);
      for (int i = 0; i < 6; i++) {
        await r.tester.pump(const Duration(milliseconds: 100));
        expect(
          _lobbyUp() || _startUp(),
          isFalse,
          reason:
              'the lobby or a Start game button was built after '
              'game_started. ${r.repro}',
        );
      }
      expect(
        find.byType(GameScreen),
        findsOneWidget,
        reason:
            'expected the board (GameScreen) after game_started, found '
            'none. ${r.repro}',
      );
      await _expectWindowGone(r, 'after game_started');
    });
  });

  group('B: game_started never arrives', () {
    row('after 4 s the lobby route takes over', (C701Rig r) async {
      await _computerSeated(r);
      await _pumpHeld(r, const Duration(milliseconds: 3500), 'before 4 s');
      _expectHeld(r, 'at 3.5 s');
      for (int i = 0; i < 10 && !_lobbyUp(); i++) {
        await r.tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byType(LobbyScreen),
        findsOneWidget,
        reason:
            'expected the lobby route to take over by 4.5 s of test clock '
            'with no game_started, so nobody is stuck. ${r.repro}',
      );
      await _expectWindowGone(r, 'after the 4 s hold ran out');
    });
  });

  group('C: the socket drops while held', () {
    row('the lobby route takes over at once', (C701Rig r) async {
      await _computerSeated(r);
      await _pumpHeld(r, const Duration(seconds: 1), 'while held');
      _expectHeld(r, 'one second after the room answered');
      r.transport.endFromFarSide();
      for (int i = 0; i < 3; i++) {
        await r.tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byType(LobbyScreen),
        findsOneWidget,
        reason:
            'expected the lobby within 300 ms of the socket dropping, '
            'well before the 4 s hold ends. ${r.repro}',
      );
      await _expectWindowGone(r, 'after the socket dropped');
    });
  });

  group('D: a seat from the matchmaking line', () {
    row('closes the window at once and shows the lobby', (C701Rig r) async {
      await r.mount();
      await r.typeName();
      await r.enterQueue();
      await r.pushQueued(1, re: r.idOfLast('find_game'));
      await r.push('seat_assigned', <String, Object?>{
        'seat': 1,
        'seat_token': 'tok-c762-002',
      });
      await r.push('room', r.roomJson());
      await _expectWindowGone(r, 'after a seat from the line');
      await r.waitUntil(_lobbyUp, 'the lobby after a seat from the line');
    });
  });
}
