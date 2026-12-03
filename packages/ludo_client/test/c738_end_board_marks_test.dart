// C-738t: the finished game's board keeps the seat marks the board showed in
// play (order 738, work/ludo/orders/738-end-board-marks.md). The end layout's
// LudoBoard ('game-screen-board' inside the finished-game body) must draw the
// country flag of each seat that has one (board-seat-flag-<seat>) and the
// computer mark of each computer seat (board-seat-bot-<seat>), exactly as the
// in-play board does.
//
// Real GameScreen over a real RoomController on FakeTransport, the room frame
// is a decoded wire frame in state FINISHED; nothing is mocked but the socket.
// Seats: 0 country AE, 1 country SY, 2 no country, 3 a computer seat (bot set,
// no country).
//
// Every find is scoped to the descendants of the end layout's board, so the
// end card's own place rows (end-card-flag-<seat>) cannot satisfy it.
//
// Time is the test clock in explicit pumps; never pumpAndSettle. Every failure
// line names the scenario, the locale, what was expected and what was
// observed. There is no random seed: the scenario is the case name. Rerun:
//   cd packages/ludo_client && flock /tmp/ludo-suite.lock flutter test \
//     test/c738_end_board_marks_test.dart --plain-name '<case name>'

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';

import 'net/fake_transport.dart';
import 'support/roll_tray_harness.dart';

const String _file = 'test/c738_end_board_marks_test.dart';

const List<Locale> _locales = <Locale>[Locale('en'), Locale('ar')];

const List<int> _yard = <int>[-1, -1, -1, -1];

const Key _boardKey = Key('game-screen-board');

int _idSeq = 0;

String _wire(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c738t-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

/// One seat as the wire writes it; [bot] makes it a computer seat.
Map<String, Object?> _seat(
  int seat,
  String name, {
  String? country,
  int? bot,
}) => <String, Object?>{
  'seat': seat,
  'name': name,
  'connected': true,
  'tokens': _yard,
  'client_seed': null,
  'seed_origin': bot != null ? 'server' : null,
  'drought': 0,
  'via': bot != null ? 'bot' : (seat == 0 ? 'host' : 'link'),
  'bot': ?bot,
  'country': country,
};

const String _setup =
    'finished 4-seat room, me seat 0 host; seat 0 AE, seat 1 SY, seat 2 no '
    'country, seat 3 computer (bot 2, no country); placings [1, 0, 3, 2]';

List<String> _screenTexts() => <String>[
  for (final Element e in find.byType(RichText).evaluate())
    (e.widget as RichText).text.toPlainText(),
];

String _why(String name, Locale locale, List<String> sent, String expected) =>
    'C-738t "$name" [${locale.languageCode}]: expected $expected. Setup: '
    '$_setup. Sent: $sent. On screen: ${_screenTexts()}. No seed, the '
    'scenario is the case name; rerun: cd packages/ludo_client && flock '
    "/tmp/ludo-suite.lock flutter test $_file --plain-name '$name'";

Future<void> _pump(WidgetTester tester, int ms) async {
  int left = ms;
  while (left > 0) {
    final int d = left < 100 ? left : 100;
    await tester.pump(Duration(milliseconds: d));
    left -= d;
  }
}

void main() {
  for (final Locale locale in _locales) {
    final String name =
        'end board keeps flags and computer mark '
        '[${locale.languageCode}]';
    testWidgets(name, (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 1400);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final FakeTransport transport = FakeTransport();
      bool first = true;
      final RoomController controller = RoomController(
        serverUrl: Uri.parse('wss://c738t-table.invalid/ws'),
        connect: (Uri url) async {
          if (!first) {
            throw StateError('c738t: a second connect was not expected');
          }
          first = false;
          return transport as WireTransport;
        },
        autoReconnectDelays: const <Duration>[],
      );
      final Future<void> created = controller.createRoom(
        name: 'Sam',
        players: 4,
      );
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
      final String id = requestIdOf(transport.sentRaw.last);
      transport.pushText(
        _wire('seat_assigned', <String, Object?>{
          'seat': 0,
          'seat_token': 'tok-c738t-0',
        }),
      );
      transport.pushText(
        _wire('room', <String, Object?>{
          'code': 'K7M2QP',
          'state': 'FINISHED',
          'host_seat': 0,
          'players': 4,
          'open': false,
          'rules': <String, Object?>{
            'blocks': true,
            'capture_bonus': true,
            'turn_seconds': 45,
            'ruleset': '2026-11',
          },
          'chain_commit': 'a' * 64,
          'chain_index': 0,
          'game_id': 'aaaaaaaaaaaaaaaa',
          'client_seeds': null,
          'seats': <Map<String, Object?>>[
            _seat(0, 'Sam', country: 'AE'),
            _seat(1, 'Ann', country: 'SY'),
            _seat(2, 'Bob'),
            _seat(3, 'Nono', bot: 2),
          ],
          'turn': null,
          'winner': 1,
          'seq': 1,
          'placings': const <int>[1, 0, 3, 2],
          'retired': const <int>[],
          'link_id': 't5k2q9a-x7m3pd',
          'guest_approval': false,
          'knocks': const <Object?>[],
          'verify_url': 'https://c738t.invalid/verify/1',
        }, re: id),
      );
      await created;
      final RollTrayDrive drive = RollTrayDrive(
        controller: controller,
        transport: transport,
        feedback: RecordingFeedback(),
        lastSeq: controller.room!.seq,
        enqueueTransport: (FakeTransport t) {},
      );
      await mountGame(tester, drive, locale: locale);
      await _pump(tester, 2000);

      final List<String> sent = <String>[
        for (final String raw in transport.sentRaw)
          (jsonDecode(raw) as Map<String, Object?>)['t']! as String,
      ];
      String why(String expected) => _why(name, locale, sent, expected);

      // Fixture checks: a rig fault must not read as the defect.
      expect(
        find.byKey(const Key('end-card-places')),
        findsOneWidget,
        reason: why('fixture: the finished end card lists its places'),
      );
      final Finder board = find.byKey(_boardKey);
      expect(
        board,
        findsOneWidget,
        reason: why('fixture: one game-screen-board in the end layout'),
      );
      expect(
        find.byKey(const Key('board-seat-name-0')),
        findsOneWidget,
        reason: why('fixture: the end board draws the seat name chips'),
      );

      Finder onBoard(String key) =>
          find.descendant(of: board, matching: find.byKey(Key(key)));

      for (final int seat in <int>[0, 1]) {
        expect(
          onBoard('board-seat-flag-$seat'),
          findsOneWidget,
          reason: why(
            'board-seat-flag-$seat on the end board (seat $seat has a '
            'country)',
          ),
        );
      }
      for (final int seat in <int>[2, 3]) {
        expect(
          onBoard('board-seat-flag-$seat'),
          findsNothing,
          reason: why(
            'no board-seat-flag-$seat on the end board (seat $seat has no '
            'country)',
          ),
        );
      }
      expect(
        onBoard('board-seat-bot-3'),
        findsOneWidget,
        reason: why('board-seat-bot-3 on the end board (seat 3 is a computer)'),
      );
      for (final int seat in <int>[0, 1, 2]) {
        expect(
          onBoard('board-seat-bot-$seat'),
          findsNothing,
          reason: why(
            'no board-seat-bot-$seat on the end board (seat $seat is a '
            'person)',
          ),
        );
      }
      expect(
        tester.takeException(),
        isNull,
        reason: why('no exception while building the end board'),
      );

      await releaseGame(tester, drive);
    });
  }
}
