// The table's corner controls: the quick message button over the mic at the
// bottom end of the screen (the right in English, the left in Arabic), the
// mic's line shown for a few seconds after each change, the long press that
// opens who can hear this phone, and the corner giving the die row to my own
// roll queue.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_corner.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/fake_voice_engine.dart';
import 'support/roll_tray_harness.dart';

final Finder _mic = find.byKey(const Key('voice-mic-button'));
final Finder _chat = find.byKey(const Key('game-chat-button'));
final Finder _board = find.byKey(const Key('game-screen-board'));
final Finder _micBox = find.byKey(const Key('game-corner-mic'));
final Finder _chatBox = find.byKey(const Key('game-corner-chat'));
Finder _line(String id) => find.byKey(Key('voice-mic-line-$id'));

/// The painted board: the largest square in its rectangle, centred.
Rect _painted(Rect rect) => Rect.fromCenter(
  center: rect.center,
  width: rect.shortestSide,
  height: rect.shortestSide,
);

Future<RollTrayDrive> _open(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Map<String, Object?>? turn,
  Size size = const Size(360, 800),
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final RollTrayDrive drive = await connectPlaying(
    tester,
    turn: turn ?? awaitRollTurn(1),
    seats: <Map<String, Object?>>[
      seatJson(0, name: 'Sam'),
      seatJson(1, name: 'Bob'),
    ],
    mySeat: 0,
    players: 2,
    gameId: 'corner-1',
  );
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: drive.feedback,
        child: GameScreen(
          controller: drive.controller,
          voiceClientEnabled: true,
          voiceEngine: FakeVoiceEngine()..granted = true,
        ),
      ),
      locale: locale,
      disableAnimations: true,
    ),
  );
  await tester.pump();
  await tester.pump();
  return drive;
}

Future<void> _voiceState(WidgetTester tester, RollTrayDrive drive) async {
  await pushRaw(
    tester,
    drive,
    c749Frame(
      type: 'voice_state',
      data: <String, Object?>{
        'pairs': <Map<String, Object?>>[
          <String, Object?>{'from': 0, 'to': 1, 'state': 'none'},
        ],
        'mic_on': const <int>[],
        'unavailable': const <int>[],
      },
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    final bool ar = locale.languageCode == 'ar';
    testWidgets('${locale.languageCode}: the chat button stands over the mic '
        'under the board, at the end side, each at least 48 dp', (
      tester,
    ) async {
      final RollTrayDrive drive = await _open(tester, locale: locale);
      await _voiceState(tester, drive);
      final Rect board = _painted(tester.getRect(_board));
      final Rect chat = tester.getRect(_chatBox);
      final Rect mic = tester.getRect(_micBox);
      expect(mic.width, kCornerMicSize);
      expect(chat.width, kCornerChatSize);
      expect(chat.top, greaterThanOrEqualTo(board.bottom));
      expect(mic.top, greaterThanOrEqualTo(chat.bottom));
      expect((chat.center.dx - mic.center.dx).abs(), lessThan(0.5));
      if (ar) {
        expect(mic.left, lessThan(48), reason: 'mirrored to the left');
      } else {
        expect(mic.right, greaterThan(360 - 48), reason: 'at the right');
      }
      // Neither is in the header row any more.
      final Rect sound = tester.getRect(
        find.byKey(const Key('game-sound-toggle')),
      );
      expect(chat.top, greaterThan(sound.bottom));
      await releaseGame(tester, drive);
    });
  }

  testWidgets('the die stays centred on the board beside the corner', (
    tester,
  ) async {
    final RollTrayDrive drive = await _open(tester, turn: awaitRollTurn(0));
    await _voiceState(tester, drive);
    final Rect board = tester.getRect(_board);
    final Rect die = tester.getRect(find.byKey(const Key('game-die')));
    expect((die.center.dx - board.center.dx).abs(), lessThan(0.5));
    expect(die.right, lessThan(tester.getRect(_micBox).left));
    await releaseGame(tester, drive);
  });

  testWidgets('the mic line shows for 3 s on entry, then the button carries '
      'the state; a change shows the new line for 3 s', (tester) async {
    final RollTrayDrive drive = await _open(tester);
    await _voiceState(tester, drive);
    expect(_line('muted'), findsOneWidget);
    expect(tester.getSemantics(_mic).label, 'Talk by voice');
    await tester.pump(kMicLineLife);
    await tester.pump();
    expect(_line('muted'), findsNothing);
    expect(find.byKey(const Key('voice-mic-off')), findsOneWidget);
    await tester.tap(_mic);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_line('nobodyYet'), findsOneWidget);
    await tester.pump(kMicLineLife);
    await tester.pump();
    expect(_line('nobodyYet'), findsNothing);
    expect(find.byKey(const Key('voice-mic-on')), findsOneWidget);
    await releaseGame(tester, drive);
  });

  testWidgets('a long press on the mic opens who can hear this phone', (
    tester,
  ) async {
    final RollTrayDrive drive = await _open(tester);
    await _voiceState(tester, drive);
    await tester.pump(kMicLineLife);
    await tester.longPress(_mic);
    await tester.pumpAndSettle();
    expect(find.text('You asked the players to hear you…'), findsOneWidget);
    await releaseGame(tester, drive);
  });

  testWidgets('with my roll queue in the tray the corner holds the mic alone, '
      'at 48 dp, under the tray row', (tester) async {
    final RollTrayDrive drive = await _open(
      tester,
      turn: awaitRollTurn(0, queue: const <int>[6, 6]),
    );
    await _voiceState(tester, drive);
    expect(_chat, findsNothing);
    expect(tester.getRect(_micBox).width, kCornerMicSmall);
    final Rect tray = tester.getRect(find.byKey(const Key('game-roll-tray')));
    expect(tester.getRect(_micBox).top, greaterThanOrEqualTo(tray.bottom));
    await releaseGame(tester, drive);
  });

  testWidgets('the mic and chat line take no board height: the board is the '
      'same size with and without them', (tester) async {
    final RollTrayDrive drive = await _open(tester, size: const Size(360, 592));
    final double before = tester.getRect(_board).height;
    await _voiceState(tester, drive);
    expect(tester.getRect(_board).height, before);
    await releaseGame(tester, drive);
  });
}
