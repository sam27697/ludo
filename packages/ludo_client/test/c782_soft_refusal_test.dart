// Order 782, RETURN 1: a start_game, fill_computer or rematch answered
// MAINTENANCE or COMPUTER_UNAVAILABLE is a refusal for a room that is alive
// (docs/PROTOCOL.md section 48.1 item 4: maintenance never closes a room).
//
// Three layers, written from the order's RETURN 1 text:
//   1. RoomController over a FakeTransport: for each of the three requests and
//      each of the two codes the phase stays connected, the connection stays
//      the current one, errorCode carries the code and listeners are told.
//      Controls: a non-soft code on each request still fails the controller as
//      before, and fillComputer() keeps returning the soft code.
//   2. LobbyScreen: a refused Start shows `lobby-start-refused` under the
//      Start control with the lobbyErrorMessage words, the neutral icon (not
//      the refusal mark), plays the invalid-tap cue once, and clears on the
//      next Start tap and when the room changes phase.
//   3. GameScreen end card: a rematch refused MAINTENANCE shows
//      `end-card-rematch-refused` with errorMaintenance, the neutral icon, the
//      rematch control still present, and clears on the next tap.
//
// Nothing is random: a scenario is its test name. Every failure reason names
// the scenario, the frames pushed and the replay command:
//   cd packages/ludo_client && flutter test test/c782_soft_refusal_test.dart \
//     --plain-name '<test name>'

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/code_ban_notice.dart' show RefusalNoticeMark;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _file = 'c782_soft_refusal_test.dart';
const String _roomCode = 'K7M2QP';

/// The two codes RETURN 1 item 1 makes soft on the three in-room requests.
const List<String> _softCodes = <String>['MAINTENANCE', 'COMPUTER_UNAVAILABLE'];

/// The order's table: exact words, EN and AR.
const Map<String, String> _en = <String, String>{
  'MAINTENANCE': 'New games are paused for a few minutes. Try again soon.',
  'COMPUTER_UNAVAILABLE':
      'Playing the computer is off for now. Invite a friend instead.',
};
const Map<String, String> _ar = <String, String>{
  'MAINTENANCE': 'الألعاب الجديدة موقّفة كم دقيقة. جرّب بعد شوي.',
  'COMPUTER_UNAVAILABLE': 'اللعب ضد الكمبيوتر مسكّر هلّق. اعزم صاحبك بدالها.',
};

String _wordsFor(Locale locale, String code) =>
    (locale.languageCode == 'ar' ? _ar : _en)[code]!;

// --- wire helpers ----------------------------------------------------------

int _serverIdSeq = 0;

String _frame(String type, Map<String, Object?> data, {String? re}) {
  _serverIdSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c782-srv-${_serverIdSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

String _idOf(String sent) => _decode(sent)['id']! as String;
String _typeOf(String sent) => _decode(sent)['t']! as String;

Map<String, Object?> _roomJson({
  required String state,
  required int seq,
  required int players,
  String? gameId,
}) => <String, Object?>{
  'code': _roomCode,
  'state': state,
  'host_seat': 0,
  'players': players,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': '00' * 32,
  'chain_index': 0,
  'game_id': gameId,
  'client_seeds': gameId == null ? null : '0:s0|1:s1|2:s2|3:s3',
  'seats': <Map<String, Object?>>[
    for (final int s in players == 2 ? <int>[0, 2] : <int>[0, 1, 2, 3])
      <String, Object?>{
        'seat': s,
        'name': s == 0 ? 'Sam' : 'Bob$s',
        'connected': true,
        'tokens': const <int>[-1, -1, -1, -1],
        'client_seed': null,
        'seed_origin': null,
      },
  ],
  'turn': null,
  'winner': null,
  'seq': seq,
};

class _Connector {
  _Connector(this.transport);
  final FakeTransport transport;
  int calls = 0;
  Future<WireTransport> call(Uri url) async {
    calls += 1;
    if (calls > 1) {
      throw StateError('c782 rig: a second connect was not expected');
    }
    return transport;
  }
}

class _Recording implements FeedbackService {
  final List<FeedbackCue> played = <FeedbackCue>[];
  @override
  void play(FeedbackCue cue) => played.add(cue);
}

String _replay(String name) =>
    "reproduce: cd packages/ludo_client && flutter test test/$_file "
    "--plain-name '$name'";

String _texts(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((Text t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .where((String s) => s.isNotEmpty)
    .toList()
    .toString();

// --- layer 1: RoomController -----------------------------------------------

Future<(RoomController, FakeTransport, _Connector)>
_connectedController() async {
  final FakeTransport transport = FakeTransport();
  final _Connector connector = _Connector(transport);
  final RoomController controller = RoomController(
    serverUrl: Uri.parse('wss://c782.invalid/ws'),
    connect: connector.call,
    autoReconnectDelays: const <Duration>[],
  );
  final Future<void> future = controller.createRoom(name: 'Sam', players: 4);
  await pumpEventQueue();
  final String id = _idOf(transport.sentRaw.last);
  transport.pushText(
    _frame('seat_assigned', <String, Object?>{
      'seat': 0,
      'seat_token': 'tok-c782',
    }),
  );
  transport.pushText(
    _frame('room', _roomJson(state: 'LOBBY', seq: 1, players: 4), re: id),
  );
  await future;
  return (controller, transport, connector);
}

class _Request {
  const _Request(this.wire, this.send);
  final String wire;
  final Future<Object?> Function(RoomController c) send;
}

final List<_Request> _requests = <_Request>[
  _Request('start_game', (RoomController c) => c.startGame()),
  _Request('fill_computer', (RoomController c) => c.fillComputer()),
  _Request('rematch', (RoomController c) => c.rematch()),
];

void _controllerTests() {
  for (final _Request req in _requests) {
    for (final String code in _softCodes) {
      final String name =
          'controller: ${req.wire} answered $code keeps the room alive';
      test(name, () async {
        final (
          RoomController controller,
          FakeTransport transport,
          _Connector connector,
        ) = await _connectedController();
        addTearDown(controller.dispose);
        int notified = 0;
        controller.addListener(() => notified += 1);
        final String why = 'scenario "$name"; ${_replay(name)}';

        final Future<Object?> future = req.send(controller);
        await pumpEventQueue();
        expect(
          _typeOf(transport.sentRaw.last),
          req.wire,
          reason: 'fixture: expected a ${req.wire} on the wire. $why',
        );
        transport.pushText(
          _frame('error', <String, Object?>{
            'code': code,
            'message': 'refused: $code',
          }, re: _idOf(transport.sentRaw.last)),
        );
        final Object? result = await future;

        expect(
          controller.phase,
          RoomPhase.connected,
          reason:
              'expected phase connected after ${req.wire} answered $code '
              '(48.1 item 4: a room that is alive is not closed), got '
              '${controller.phase}. $why',
        );
        expect(
          controller.errorCode,
          code,
          reason:
              'expected errorCode $code after ${req.wire}, got '
              '${controller.errorCode}. $why',
        );
        expect(
          notified,
          greaterThan(0),
          reason: 'expected listeners notified of the refusal. $why',
        );
        expect(
          transport.isClosed,
          isFalse,
          reason: 'expected the current connection kept open. $why',
        );
        expect(
          connector.calls,
          1,
          reason: 'expected no second connection to be opened. $why',
        );
        expect(
          controller.room,
          isNotNull,
          reason: 'expected the room snapshot kept. $why',
        );
        if (req.wire == 'fill_computer') {
          expect(
            result,
            code,
            reason:
                'fillComputer() must keep returning the refusal code (it '
                'feeds lobby-fill-computer-error), returned $result. $why',
          );
        }

        // The connection is still the one that reduces frames.
        transport.pushText(
          _frame('player_joined', <String, Object?>{
            'seat': 1,
            'name': 'Ann',
            'seq': controller.room!.seq + 1,
          }),
        );
        await pumpEventQueue();
        expect(
          controller.room!.seq,
          2,
          reason:
              'expected a contiguous push after the refusal to be reduced '
              'on the same connection. $why',
        );

        // And a second request still goes out on it.
        final int sentBefore = transport.sentRaw.length;
        final Future<Object?> again = req.send(controller);
        await pumpEventQueue();
        expect(
          transport.sentRaw.length,
          sentBefore + 1,
          reason: 'expected a second ${req.wire} to be sent. $why',
        );
        transport.pushText(
          _frame('error', <String, Object?>{
            'code': code,
            'message': 'refused again',
          }, re: _idOf(transport.sentRaw.last)),
        );
        await again;
        expect(
          controller.phase,
          RoomPhase.connected,
          reason: 'expected phase connected after the second refusal. $why',
        );
      });
    }

    final String control =
        'controller: ${req.wire} answered a non-soft code still fails';
    test(control, () async {
      final (RoomController controller, FakeTransport transport, _Connector _) =
          await _connectedController();
      addTearDown(controller.dispose);
      final String why = 'scenario "$control"; ${_replay(control)}';
      final Future<Object?> future = req.send(controller);
      await pumpEventQueue();
      transport.pushText(
        _frame('error', <String, Object?>{
          'code': 'INTERNAL_ERROR',
          'message': 'boom',
        }, re: _idOf(transport.sentRaw.last)),
      );
      await future;
      expect(
        controller.phase,
        RoomPhase.failed,
        reason:
            'expected ${req.wire} answered INTERNAL_ERROR to keep its '
            'current path (phase failed), got ${controller.phase}. $why',
      );
      expect(
        controller.errorCode,
        'INTERNAL_ERROR',
        reason: 'expected errorCode INTERNAL_ERROR. $why',
      );
    });
  }

  const String soft = 'controller: fillComputer WRONG_PHASE still soft';
  test(soft, () async {
    final (RoomController controller, FakeTransport transport, _Connector _) =
        await _connectedController();
    addTearDown(controller.dispose);
    final Future<String?> future = controller.fillComputer();
    await pumpEventQueue();
    transport.pushText(
      _frame('error', <String, Object?>{
        'code': 'WRONG_PHASE',
        'message': 'no',
      }, re: _idOf(transport.sentRaw.last)),
    );
    expect(
      await future,
      'WRONG_PHASE',
      reason: 'expected the existing soft path unchanged. ${_replay(soft)}',
    );
    expect(controller.phase, RoomPhase.connected, reason: _replay(soft));
  });
}

// --- shared widget scaffolding ---------------------------------------------

Widget _app(Locale locale, Widget home, {FeedbackService? feedback}) {
  final Widget body = feedback == null
      ? home
      : FeedbackScope(
          settings: FeedbackSettings.forTest(),
          service: feedback,
          child: home,
        );
  return MaterialApp(
    locale: locale,
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: body,
  );
}

void _expectNeutralIcon(Finder line, String why) {
  expect(
    find.descendant(
      of: line,
      matching: find.byIcon(Icons.info_outline_rounded),
    ),
    findsOneWidget,
    reason: 'expected the neutral info icon inside the line. $why',
  );
  expect(
    find.descendant(of: line, matching: find.byType(RefusalNoticeMark)),
    findsNothing,
    reason: 'expected no refusal mark inside the line. $why',
  );
  expect(
    find.descendant(of: line, matching: find.byIcon(Icons.cancel_rounded)),
    findsNothing,
    reason: 'expected no cancel (refusal) icon inside the line. $why',
  );
}

// --- layer 2: LobbyScreen --------------------------------------------------

class _LobbyRig {
  _LobbyRig(this.tester, this.name, this.locale);
  final WidgetTester tester;
  final String name;
  final Locale locale;
  late final RoomController controller;
  late final FakeTransport transport;
  final _Recording feedback = _Recording();
  final List<String> pushed = <String>[];

  AppLocalizations get loc => lookupAppLocalizations(locale);

  String get why =>
      'scenario "$name"; pushed ${pushed.join(' | ')}; sent '
      '${transport.sentRaw.map(_typeOf).toList()}. ${_replay(name)}';

  Future<void> open() async {
    transport = FakeTransport();
    final _Connector connector = _Connector(transport);
    controller = RoomController(
      serverUrl: Uri.parse('wss://c782.invalid/ws'),
      connect: connector.call,
      autoReconnectDelays: const <Duration>[],
    );
    addTearDown(controller.dispose);
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        locale,
        LobbyScreen(
          controller: controller,
          action: LobbyAction.create,
          playerName: 'Sam',
          players: 4,
        ),
        feedback: feedback,
      ),
    );
    await tester.pump();
    final String reqId = _idOf(transport.sentRaw.last);
    transport.pushText(
      _frame('seat_assigned', <String, Object?>{
        'seat': 0,
        'seat_token': 'tok-c782',
      }),
    );
    // A full room: the Start control is `lobby-start-button`.
    transport.pushText(
      _frame('room', _roomJson(state: 'LOBBY', seq: 1, players: 4), re: reqId),
    );
    pushed.add('seat_assigned + room(LOBBY, 4 of 4 seated)');
    await tester.pump();
    await tester.pump();
    expect(
      controller.phase,
      RoomPhase.connected,
      reason: 'fixture: expected connected. $why',
    );
    expect(
      find.byKey(const Key('lobby-start-button')),
      findsOneWidget,
      reason: 'fixture: expected the Start control. $why',
    );
  }

  Future<void> tapStart() async {
    await tester.tap(find.byKey(const Key('lobby-start-button')));
    await tester.pump();
    await tester.pump();
  }

  Future<void> refuse(String code) async {
    final String id = _idOf(
      transport.sentRaw.lastWhere((String s) => _typeOf(s) == 'start_game'),
    );
    pushed.add('error $code re start_game');
    transport.pushText(
      _frame('error', <String, Object?>{
        'code': code,
        'message': 'refused: $code',
      }, re: id),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  int get invalidTaps => feedback.played
      .where((FeedbackCue c) => c == FeedbackCue.invalidTap)
      .length;
}

void _lobbyTests() {
  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    for (final String code in _softCodes) {
      final String name =
          'lobby ${locale.languageCode}: Start refused $code shows '
          'lobby-start-refused';
      testWidgets(name, (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final _LobbyRig r = _LobbyRig(tester, name, locale);
        await r.open();
        final String words = _wordsFor(locale, code);
        final int cuesBefore = r.invalidTaps;
        await r.tapStart();
        expect(
          find.byKey(const Key('lobby-start-refused')),
          findsNothing,
          reason: 'expected no refusal line before the answer. ${r.why}',
        );
        await r.refuse(code);

        expect(
          r.controller.phase,
          RoomPhase.connected,
          reason:
              'expected the lobby to stay connected, got '
              '${r.controller.phase}. ${r.why}',
        );
        final Finder line = find.byKey(const Key('lobby-start-refused'));
        expect(
          line,
          findsOneWidget,
          reason:
              'expected one lobby-start-refused line after $code. '
              'Screen: ${_texts(tester)}. ${r.why}',
        );
        expect(
          find.descendant(of: line, matching: find.text(words)),
          findsOneWidget,
          reason: 'expected the words "$words" in the line. ${r.why}',
        );
        _expectNeutralIcon(line, r.why);
        expect(
          r.invalidTaps - cuesBefore,
          1,
          reason:
              'expected the invalid-tap cue once for the refusal, saw '
              '${r.invalidTaps - cuesBefore}. ${r.why}',
        );
        expect(
          find.byKey(const Key('lobby-error-card')),
          findsNothing,
          reason: 'expected no connection-lost card. ${r.why}',
        );

        // Under the Start control, which is still offered.
        final Rect startRect = tester.getRect(
          find.byKey(const Key('lobby-start-button')),
        );
        final Rect lineRect = tester.getRect(line);
        expect(
          lineRect.top,
          greaterThanOrEqualTo(startRect.bottom - 0.5),
          reason:
              'expected the line under the Start control: line $lineRect, '
              'start $startRect. ${r.why}',
        );

        // Cleared by the next Start tap, before the server answers.
        await r.tapStart();
        expect(
          find.byKey(const Key('lobby-start-refused')),
          findsNothing,
          reason: 'expected the line cleared by the next Start tap. ${r.why}',
        );
        // A second refusal of the same code shows it again, cue once more.
        await r.refuse(code);
        expect(
          find.byKey(const Key('lobby-start-refused')),
          findsOneWidget,
          reason: 'expected the line again after a second refusal. ${r.why}',
        );
        expect(
          r.invalidTaps - cuesBefore,
          2,
          reason:
              'expected the cue once per refusal (2 total), saw '
              '${r.invalidTaps - cuesBefore}. ${r.why}',
        );
        await tester.pump(const Duration(seconds: 11));
      });
    }

    final String clear =
        'lobby ${locale.languageCode}: lobby-start-refused clears when the '
        'room changes phase';
    testWidgets(clear, (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final _LobbyRig r = _LobbyRig(tester, clear, locale);
      await r.open();
      await r.tapStart();
      await r.refuse('MAINTENANCE');
      expect(
        find.byKey(const Key('lobby-start-refused')),
        findsOneWidget,
        reason: 'fixture: expected the refusal line. ${r.why}',
      );
      // A frame that does not change the phase leaves the line alone.
      r.pushed.add('player_left');
      r.transport.pushText(
        _frame('player_left', <String, Object?>{
          'seat': 3,
          'reason': 'left',
          'seq': 2,
        }),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const Key('lobby-start-refused')),
        findsOneWidget,
        reason:
            'expected a same-phase frame to leave the line up. Screen: '
            '${_texts(tester)}. ${r.why}',
      );
      // The game starts: the room frame changes phase.
      r.pushed.add('room(PLAYING)');
      r.transport.pushText(
        _frame(
          'room',
          _roomJson(
            state: 'PLAYING',
            seq: 3,
            players: 4,
            gameId: '0000000000000001',
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const Key('lobby-start-refused')),
        findsNothing,
        reason:
            'expected the line cleared once the room left the lobby phase. '
            '${r.why}',
      );
      await tester.pump(const Duration(seconds: 11));
    });
  }

  const String other = 'lobby en: Start refused ROOM_STARTED shows no line';
  testWidgets(other, (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final _LobbyRig r = _LobbyRig(tester, other, const Locale('en'));
    await r.open();
    await r.tapStart();
    await r.refuse('ROOM_STARTED');
    expect(
      find.byKey(const Key('lobby-start-refused')),
      findsNothing,
      reason:
          'expected the race code ROOM_STARTED to keep its old path (no '
          'refusal line). ${r.why}',
    );
    await tester.pump(const Duration(seconds: 11));
  });
}

// --- layer 3: the end card -------------------------------------------------

class _EndRig {
  _EndRig(this.tester, this.name, this.locale);
  final WidgetTester tester;
  final String name;
  final Locale locale;
  late final RoomController controller;
  late final FakeTransport transport;
  final List<String> pushed = <String>[];
  int seq = 1;

  AppLocalizations get loc => lookupAppLocalizations(locale);

  String get why =>
      'scenario "$name"; pushed ${pushed.join(' | ')}; sent '
      '${transport.sentRaw.map(_typeOf).toList()}. ${_replay(name)}';

  Future<void> push(String type, Map<String, Object?> data) async {
    seq += 1;
    pushed.add(type);
    transport.pushText(_frame(type, <String, Object?>{...data, 'seq': seq}));
    await tester.pump();
    await tester.pump();
  }

  Future<void> open() async {
    transport = FakeTransport();
    final _Connector connector = _Connector(transport);
    controller = RoomController(
      serverUrl: Uri.parse('wss://c782.invalid/ws'),
      connect: connector.call,
    );
    addTearDown(controller.dispose);
    final Future<void> future = controller.createRoom(name: 'Sam', players: 2);
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
    final String id = _idOf(transport.sentRaw.last);
    transport.pushText(
      _frame('seat_assigned', <String, Object?>{
        'seat': 0,
        'seat_token': 'tok-c782',
      }),
    );
    transport.pushText(
      _frame('room', _roomJson(state: 'PLAYING', seq: 1, players: 2), re: id),
    );
    await future;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(locale, GameScreen(controller: controller)));
    await tester.pump();
    await push('game_started', <String, Object?>{
      'turn': 0,
      'game_id': '0000000000000001',
      'client_seeds': '0:s0|2:s2',
    });
    await push('turn', <String, Object?>{'seat': 0, 'deadline_ms': 45000});
    await push('game_over', <String, Object?>{
      'winner': 0,
      'verify_url': 'https://c782.invalid/v/1',
    });
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(
      find.byKey(const Key('end-card-rematch')),
      findsOneWidget,
      reason: 'fixture: expected the Play again control. $why',
    );
  }

  Future<void> tapRematch() async {
    await tester.tap(find.byKey(const Key('end-card-rematch')));
    await tester.pump();
    await tester.pump();
  }

  Future<void> refuse(String code) async {
    final String id = _idOf(
      transport.sentRaw.lastWhere((String s) => _typeOf(s) == 'rematch'),
    );
    pushed.add('error $code re rematch');
    transport.pushText(
      _frame('error', <String, Object?>{
        'code': code,
        'message': 'refused: $code',
      }, re: id),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  int get rematchesSent =>
      transport.sentRaw.where((String s) => _typeOf(s) == 'rematch').length;
}

void _endCardTests() {
  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    final String name =
        'end card ${locale.languageCode}: rematch refused MAINTENANCE shows '
        'end-card-rematch-refused';
    testWidgets(name, (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final _EndRig r = _EndRig(tester, name, locale);
      await r.open();
      await r.tapRematch();
      expect(
        find.byKey(const Key('end-card-rematch-refused')),
        findsNothing,
        reason: 'expected no refusal line before the answer. ${r.why}',
      );
      await r.refuse('MAINTENANCE');

      expect(
        r.controller.phase,
        RoomPhase.connected,
        reason:
            'expected the room to stay connected (48.1 item 4), got '
            '${r.controller.phase}. ${r.why}',
      );
      final Finder line = find.byKey(const Key('end-card-rematch-refused'));
      expect(
        line,
        findsOneWidget,
        reason:
            'expected one end-card-rematch-refused line. Screen: '
            '${_texts(tester)}. ${r.why}',
      );
      final String expected = _wordsFor(locale, 'MAINTENANCE');
      expect(
        find.descendant(of: line, matching: find.text(expected)),
        findsOneWidget,
        reason: 'expected the words "$expected" in the line. ${r.why}',
      );
      _expectNeutralIcon(line, r.why);
      expect(
        find.byKey(const Key('end-card-rematch')),
        findsOneWidget,
        reason: 'expected the rematch control to stay. ${r.why}',
      );
      expect(
        find.byKey(const Key('end-card-rematch-gone')),
        findsNothing,
        reason: 'expected no table-closed state. ${r.why}',
      );
      expect(
        find.byKey(const Key('end-card-rematch-waiting')),
        findsNothing,
        reason: 'expected no waiting line after a refusal. ${r.why}',
      );
      final Rect control = tester.getRect(
        find.byKey(const Key('end-card-rematch')),
      );
      final Rect lineRect = tester.getRect(line);
      expect(
        lineRect.top < control.bottom + 64 &&
            lineRect.bottom > control.top - 64,
        isTrue,
        reason:
            'expected the line beside the rematch control (within 64 dp): '
            'line $lineRect, control $control. ${r.why}',
      );

      // The control still works and the next tap clears the line.
      final int before = r.rematchesSent;
      await r.tapRematch();
      expect(
        r.rematchesSent,
        before + 1,
        reason: 'expected a second rematch to be sent on tap. ${r.why}',
      );
      expect(
        find.byKey(const Key('end-card-rematch-refused')),
        findsNothing,
        reason: 'expected the line cleared on the next tap. ${r.why}',
      );
      await tester.pump(const Duration(seconds: 11));
    });
  }

  const String other =
      'end card en: rematch refused INTERNAL_ERROR shows no refusal line';
  testWidgets(other, (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final _EndRig r = _EndRig(tester, other, const Locale('en'));
    await r.open();
    await r.tapRematch();
    await r.refuse('INTERNAL_ERROR');
    expect(
      find.byKey(const Key('end-card-rematch-refused')),
      findsNothing,
      reason:
          'expected a non-soft code to keep its old path (no refusal '
          'line). ${r.why}',
    );
    await tester.pump(const Duration(seconds: 11));
  });
}

void main() {
  _controllerTests();
  _lobbyTests();
  _endCardTests();
}
