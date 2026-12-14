// Screen proof for order 766 (X250 in-room voice, the consent half; no
// audio). A real GameScreen over a real RoomController on FakeTransport;
// every voice state is a `voice_state` or `voice_ask` frame in the shape of
// docs/PROTOCOL.md section 46.2, and every frame this phone sends is read
// back off the transport.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/voice_consent.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/end_card_chat_harness.dart'
    show kChatButtonKey, kSheetKey, chatLineKey;
import 'support/fake_voice_engine.dart';
import 'support/roll_tray_harness.dart';

const int _me = 0;

/// Seat 0 is mine, 1 and 3 are people, 2 is a computer seat.
List<Map<String, Object?>> _seats(int players) => <Map<String, Object?>>[
  seatJson(0, name: 'Sam'),
  seatJson(1, name: 'Bob'),
  if (players > 2) <String, Object?>{...seatJson(2, name: 'Cara'), 'bot': 2},
  if (players > 3) seatJson(3, name: 'Dan'),
];

class _V {
  _V(this.tester, this.drive);

  final WidgetTester tester;
  final RollTrayDrive drive;

  int get sent => drive.transport.sentRaw.length;

  List<Map<String, Object?>> framesSince(int from, String type) =>
      <Map<String, Object?>>[
        for (final String text in drive.transport.sentRaw.skip(from))
          if (frameType(text) == type) decodeFrame(text),
      ];

  List<Map<String, Object?>> dataSince(int from, String type) =>
      <Map<String, Object?>>[
        for (final Map<String, Object?> f in framesSince(from, type))
          f['d']! as Map<String, Object?>,
      ];

  List<String> voiceTypesSince(int from) => <String>[
    for (final String text in drive.transport.sentRaw.skip(from))
      if (frameType(text).startsWith('voice_')) frameType(text),
  ];

  Future<void> raw(String text) async {
    await pushRaw(tester, drive, text);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> voiceState({
    List<(int, int, String)> pairs = const <(int, int, String)>[],
    List<int> micOn = const <int>[],
    List<int> unavailable = const <int>[],
    String? re,
  }) => raw(
    c749Frame(
      type: 'voice_state',
      re: re,
      data: <String, Object?>{
        'pairs': <Map<String, Object?>>[
          for (final (int from, int to, String state) in pairs)
            <String, Object?>{'from': from, 'to': to, 'state': state},
        ],
        'mic_on': micOn,
        'unavailable': unavailable,
      },
    ),
  );

  Future<void> voiceAsk(int from) =>
      raw(c749Frame(type: 'voice_ask', data: <String, Object?>{'from': from}));

  Future<void> turnTo(int seat) async {
    await drive.push(tester, 'turn', turnFrame(seat));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  int cues(FeedbackCue cue) => cueCount(drive.feedback, cue);

  Future<void> done() => releaseGame(tester, drive);
}

Future<_V> _open(
  WidgetTester tester, {
  int players = 3,
  int turnSeat = 1,
  bool voiceClient = false,
  bool reduced = true,
  Locale locale = const Locale('en'),
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  phoneSurface(tester);
  final RollTrayDrive drive = await connectPlaying(
    tester,
    turn: awaitRollTurn(turnSeat),
    seats: _seats(players),
    mySeat: _me,
    players: players,
    gameId: 'c766-game-1',
  );
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: drive.feedback,
        child: GameScreen(
          controller: drive.controller,
          voiceClientEnabled: voiceClient,
          voiceEngine: FakeVoiceEngine()..granted = true,
        ),
      ),
      locale: locale,
      disableAnimations: reduced,
    ),
  );
  await tester.pump();
  await tester.pump();
  return _V(tester, drive);
}

Finder _mute(int seat) => find.byKey(Key('voice-mute-$seat'));
Finder _muteOn(int seat) => find.byKey(Key('voice-mute-$seat-on'));
Finder _muteOff(int seat) => find.byKey(Key('voice-mute-$seat-off'));
const Key _sheet = Key('voice-ask-sheet');

void main() {
  testWidgets('a mute button on every human opponent, none on a computer '
      'seat or my own, each at least 48 dp', (tester) async {
    final _V v = await _open(tester, players: 4);
    expect(_mute(1), findsOneWidget, reason: 'seat 1 is a person');
    expect(_mute(3), findsOneWidget, reason: 'seat 3 is a person');
    expect(_mute(2), findsNothing, reason: 'seat 2 is a computer seat');
    expect(_mute(0), findsNothing, reason: 'no mute on my own seat');
    for (final int seat in <int>[1, 3]) {
      final Size size = tester.getSize(_mute(seat));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    }
    await v.done();
  });

  testWidgets('without a voice_state: mute hides the typed lines, sends no '
      'voice frame, and no voice part is drawn', (tester) async {
    final _V v = await _open(tester, voiceClient: true);
    expect(find.byKey(const Key('voice-mic-button')), findsNothing);
    expect(find.byKey(_sheet), findsNothing);
    expect(find.byKey(const Key('voice-allow-1')), findsNothing);

    // A voice_ask from an old-style flow with no voice_state shows nothing.
    await v.voiceAsk(1);
    expect(find.byKey(_sheet), findsNothing);

    expect(_muteOff(1), findsOneWidget, reason: 'speaker shape when unmuted');
    final int from = v.sent;
    await v.tap(_mute(1));
    expect(_muteOn(1), findsOneWidget, reason: 'crossed speaker when muted');
    expect(v.voiceTypesSince(from), isEmpty);

    await v.raw(sayFrame(seat: 1, text: 'hello there'));
    expect(
      find.byKey(chatLineKey(1)),
      findsNothing,
      reason: 'a muted seat\'s typed line is not shown',
    );

    await v.tap(_mute(1));
    expect(_muteOff(1), findsOneWidget, reason: 'the same tap unmutes');
    await v.raw(sayFrame(seat: 1, text: 'back again'));
    expect(find.byKey(chatLineKey(1)), findsOneWidget);
    expect(v.voiceTypesSince(from), isEmpty);
    await v.done();
  });

  testWidgets('with a voice_state: mute and unmute send voice_mute', (
    tester,
  ) async {
    final _V v = await _open(tester);
    await v.voiceState(pairs: const <(int, int, String)>[(1, 0, 'none')]);
    final int from = v.sent;
    await v.tap(_mute(1));
    await v.tap(_mute(1));
    expect(v.dataSince(from, 'voice_mute'), <Map<String, Object?>>[
      <String, Object?>{'seat': 1, 'on': true},
      <String, Object?>{'seat': 1, 'on': false},
    ]);
    await v.done();
  });

  testWidgets('the ask sheet waits behind my turn and shows when the turn '
      'leaves me', (tester) async {
    final _V v = await _open(tester, turnSeat: _me);
    await v.voiceState(pairs: const <(int, int, String)>[(1, 0, 'asked')]);
    await v.voiceAsk(1);
    expect(
      find.byKey(_sheet),
      findsNothing,
      reason: 'never over the board during my own turn',
    );
    expect(v.cues(FeedbackCue.voiceAsk), 0);

    await v.turnTo(1);
    expect(find.byKey(_sheet), findsOneWidget);
    expect(
      find.text('Bob wants to talk by voice. Do you want to hear them?'),
      findsOneWidget,
    );
    expect(v.cues(FeedbackCue.voiceAsk), 1);
    for (final String key in <String>[
      'voice-ask-allow',
      'voice-ask-not-now',
      'voice-ask-mute',
    ]) {
      final Size size = tester.getSize(find.byKey(Key(key)));
      expect(size.height, greaterThanOrEqualTo(48), reason: key);
    }

    // My turn again: the sheet steps aside and comes back with no new cue.
    await v.turnTo(_me);
    expect(find.byKey(_sheet), findsNothing);
    await v.turnTo(1);
    expect(find.byKey(_sheet), findsOneWidget);
    expect(v.cues(FeedbackCue.voiceAsk), 1);
    await v.done();
  });

  testWidgets('Allow sends voice_answer accept true and closes the sheet', (
    tester,
  ) async {
    final _V v = await _open(tester);
    await v.voiceState();
    await v.voiceAsk(1);
    final int from = v.sent;
    await v.tap(find.byKey(const Key('voice-ask-allow')));
    expect(v.dataSince(from, 'voice_answer'), <Map<String, Object?>>[
      <String, Object?>{'from': 1, 'accept': true},
    ]);
    expect(v.voiceTypesSince(from), <String>['voice_answer']);
    expect(find.byKey(_sheet), findsNothing);
    await v.done();
  });

  testWidgets('Not now sends accept false; "Allow Bob" on his seat later '
      'sends accept true', (tester) async {
    final _V v = await _open(tester);
    await v.voiceState();
    await v.voiceAsk(1);
    final int from = v.sent;
    await v.tap(find.byKey(const Key('voice-ask-not-now')));
    expect(v.dataSince(from, 'voice_answer'), <Map<String, Object?>>[
      <String, Object?>{'from': 1, 'accept': false},
    ]);
    expect(find.byKey(_sheet), findsNothing);

    await v.voiceState(pairs: const <(int, int, String)>[(1, 0, 'declined')]);
    final Finder allow = find.byKey(const Key('voice-allow-1'));
    expect(allow, findsOneWidget);
    expect(
      tester.getSemantics(allow).label,
      contains('Allow Bob'),
      reason: 'TalkBack names the speaker',
    );
    final int later = v.sent;
    await v.tap(allow);
    expect(v.dataSince(later, 'voice_answer'), <Map<String, Object?>>[
      <String, Object?>{'from': 1, 'accept': true},
    ]);
    await v.voiceState(pairs: const <(int, int, String)>[(1, 0, 'accepted')]);
    expect(allow, findsNothing);
    await v.done();
  });

  testWidgets('Mute on the sheet sends voice_mute on, hides the seat and '
      'closes the sheet', (tester) async {
    final _V v = await _open(tester);
    await v.voiceState();
    await v.voiceAsk(1);
    final int from = v.sent;
    await v.tap(find.byKey(const Key('voice-ask-mute')));
    expect(v.dataSince(from, 'voice_mute'), <Map<String, Object?>>[
      <String, Object?>{'seat': 1, 'on': true},
    ]);
    expect(v.framesSince(from, 'voice_answer'), isEmpty);
    expect(find.byKey(_sheet), findsNothing);
    expect(_muteOn(1), findsOneWidget);
    await v.done();
  });

  testWidgets('VOICE_UNAVAILABLE on a voice request changes nothing on '
      'screen and keeps the room', (tester) async {
    final _V v = await _open(tester);
    await v.voiceState();
    await v.voiceAsk(1);
    final int from = v.sent;
    await v.tap(find.byKey(const Key('voice-ask-allow')));
    final String id =
        v.framesSince(from, 'voice_answer').single['id']! as String;
    await v.raw(errorWith(re: id, code: 'VOICE_UNAVAILABLE'));
    expect(find.byKey(const Key('game-screen-board')), findsOneWidget);
    expect(v.drive.controller.voiceState, isNotNull);
    await v.done();
  });

  testWidgets('the speaker rows: mic button only behind the client flag, '
      'one row per human listener, mute reads as waiting', (tester) async {
    final _V off = await _open(tester, players: 4);
    await off.voiceState();
    expect(
      find.byKey(const Key('voice-mic-button')),
      findsNothing,
      reason: 'with the client flag off there is no mic button',
    );
    expect(kVoiceClientEnabled, isTrue);
    await off.done();

    final _V v = await _open(tester, players: 4, voiceClient: true);
    expect(
      find.byKey(const Key('voice-mic-button')),
      findsNothing,
      reason: 'no mic without a voice_state, even with the flag on',
    );
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'none'), (0, 3, 'none')],
    );
    final int from = v.sent;
    // Order 767: the mic tap asks and opens the mic; the line under it
    // opens the rows.
    await v.tap(find.byKey(const Key('voice-mic-button')));
    expect(v.voiceTypesSince(from), <String>['voice_talk', 'voice_mic']);
    expect(v.dataSince(from, 'voice_talk').single, isEmpty);
    await v.tap(find.byKey(const Key('voice-mic-line-layer')));
    expect(find.text('You asked the players to hear you…'), findsOneWidget);
    expect(find.byKey(const Key('voice-row-1')), findsOneWidget);
    expect(find.byKey(const Key('voice-row-3')), findsOneWidget);
    expect(
      find.byKey(const Key('voice-row-2')),
      findsNothing,
      reason: 'no row for a computer seat',
    );
    expect(find.byKey(const Key('voice-row-1-waiting')), findsOneWidget);

    // Seat 3 muted me after accepting: the server reports "asked".
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'accepted'), (0, 3, 'asked')],
    );
    expect(find.byKey(const Key('voice-row-1-accepted')), findsOneWidget);
    expect(find.byKey(const Key('voice-row-3-waiting')), findsOneWidget);
    expect(v.cues(FeedbackCue.voiceAccepted), 1);

    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'declined')],
      unavailable: const <int>[3],
    );
    expect(find.byKey(const Key('voice-row-1-declined')), findsOneWidget);
    expect(find.byKey(const Key('voice-row-3-unavailable')), findsOneWidget);
    expect(v.cues(FeedbackCue.voiceDeclined), 1);
    expect(
      tester.getSemantics(find.byKey(const Key('voice-row-1'))).label,
      'Bob: declined',
    );
    await v.done();
  });

  testWidgets('Report voice sits in the chat sheet only with a voice_state '
      'and sends voice_report', (tester) async {
    final _V v = await _open(tester, players: 4);
    await v.tap(find.byKey(kChatButtonKey));
    expect(find.byKey(kSheetKey), findsOneWidget);
    expect(find.byKey(const Key('voice-report-1')), findsNothing);
    await tester.tapAt(const Offset(180, 4));
    await tester.pump(const Duration(milliseconds: 400));

    await v.voiceState();
    await v.tap(find.byKey(kChatButtonKey));
    expect(find.byKey(const Key('voice-report-1')), findsOneWidget);
    expect(find.byKey(const Key('voice-report-3')), findsOneWidget);
    expect(find.byKey(const Key('voice-report-2')), findsNothing);
    final int from = v.sent;
    await v.tap(find.byKey(const Key('voice-report-1')));
    expect(v.dataSince(from, 'voice_report'), <Map<String, Object?>>[
      <String, Object?>{'seat': 1},
    ]);
    expect(find.text('Reported'), findsOneWidget);
    await v.done();
  });

  testWidgets('Arabic, right to left: the ask line and the mute label', (
    tester,
  ) async {
    final _V v = await _open(tester, locale: const Locale('ar'));
    await v.voiceState();
    await v.voiceAsk(1);
    expect(
      find.text('اللاعب Bob بدو يحكي صوتي، بتقبل تسمع صوته؟'),
      findsOneWidget,
    );
    expect(
      Directionality.of(tester.element(find.byKey(_sheet))),
      TextDirection.rtl,
    );
    expect(tester.getSemantics(_mute(1)).label, contains('اكتم Bob'));
    await v.done();
  });

  testWidgets('motion on: the sheet slides in within 900 ms and settles', (
    tester,
  ) async {
    final _V v = await _open(tester, reduced: false);
    await v.voiceState();
    await v.voiceAsk(1);
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byKey(_sheet), findsOneWidget);
    expect(kVoiceAskEntrance.inMilliseconds, lessThanOrEqualTo(900));
    await v.done();
  });
}
