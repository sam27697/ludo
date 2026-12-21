// The table's message log: the last three lines with who sent each, in the
// header band once each line's bubble has gone, for 12 s after the newest,
// in front of the seat strip, which shows again after. Read-only, one
// TalkBack node, right to left in Arabic, and seats this phone muted stay
// out.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/chat_bubble.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/message_log.dart';
import 'package:ludo_client/src/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/fake_voice_engine.dart';
import 'support/roll_tray_harness.dart';

final Finder _log = find.byKey(const Key('game-message-log'));
final Finder _strip = find.byKey(const Key('game-seat-pip-strip'));

Future<RollTrayDrive> _open(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  phoneSurface(tester);
  final RollTrayDrive drive = await connectPlaying(
    tester,
    turn: awaitRollTurn(1),
    seats: <Map<String, Object?>>[
      seatJson(0, name: 'Sam'),
      seatJson(1, name: 'Bob'),
      seatJson(2, name: 'Cara'),
      seatJson(3, name: 'Dan'),
    ],
    mySeat: 0,
    players: 4,
    gameId: 'log-1',
  );
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: drive.feedback,
        child: GameScreen(
          controller: drive.controller,
          voiceClientEnabled: true,
          voiceEngine: FakeVoiceEngine(),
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

/// One quick message from [seat], then past its bubble's life.
Future<void> _say(
  WidgetTester tester,
  RollTrayDrive drive,
  int seat,
  String id,
) async {
  await pushRaw(tester, drive, emoteFrame(seat: seat, emote: id));
  await tester.pump(kChatBubbleLife + const Duration(milliseconds: 200));
}

List<String> _lines(WidgetTester tester) => <String>[
  for (int i = 0; i < kMessageLogLines; i++)
    if (tester.any(find.byKey(Key('game-message-log-line-$i'))))
      tester
          .widget<Text>(
            find.descendant(
              of: find.byKey(Key('game-message-log-line-$i')),
              matching: find.byType(Text),
            ),
          )
          .data!,
];

double _stripOpacity(WidgetTester tester) {
  final Finder fade = find.ancestor(of: _strip, matching: find.byType(Opacity));
  return fade.evaluate().isEmpty
      ? 1
      : tester.widget<Opacity>(fade.first).opacity;
}

void main() {
  testWidgets('three lines, oldest first, each with who sent it; a fourth '
      'pushes the oldest out', (tester) async {
    final RollTrayDrive drive = await _open(tester);
    expect(_log, findsNothing);
    await _say(tester, drive, 1, 'good_luck');
    expect(_log, findsOneWidget, reason: 'after the bubble, in the log');
    await _say(tester, drive, 2, 'nice');
    await _say(tester, drive, 3, 'hi');
    List<String> lines = _lines(tester);
    expect(lines, hasLength(3));
    expect(lines[0], startsWith('Bob: '));
    expect(lines[1], startsWith('Cara: '));
    expect(lines[2], startsWith('Dan: '));
    await _say(tester, drive, 1, 'oops');
    lines = _lines(tester);
    expect(lines.first, startsWith('Cara: '));
    expect(lines.last, startsWith('Bob: '));
    await releaseGame(tester, drive);
  });

  testWidgets('not while the bubble is up; the strip fades behind the log '
      'and comes back 12 s after the newest line', (tester) async {
    final RollTrayDrive drive = await _open(tester);
    await pushRaw(tester, drive, emoteFrame(seat: 1, emote: 'hi'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_log, findsNothing, reason: 'the bubble shows the line first');
    await tester.pump(kChatBubbleLife);
    expect(_log, findsOneWidget);
    expect(_stripOpacity(tester), 0);
    await tester.pump(kMessageLogLife);
    await tester.pump();
    expect(_log, findsNothing);
    expect(_stripOpacity(tester), 1);
    await releaseGame(tester, drive);
  });

  testWidgets('TalkBack reads the log as one node, takes no tap', (
    tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final RollTrayDrive drive = await _open(tester);
    await _say(tester, drive, 1, 'good_luck');
    await _say(tester, drive, 2, 'nice');
    final SemanticsNode node = tester.getSemantics(_log);
    expect(node.label, startsWith('Last messages: Bob: '));
    expect(node.label, contains('Cara: '));
    expect(node.flagsCollection.isLiveRegion, isFalse);
    expect(
      find.descendant(of: _log, matching: find.byType(IgnorePointer)),
      findsWidgets,
    );
    handle.dispose();
    await releaseGame(tester, drive);
  });

  testWidgets('Arabic: the Arabic label, and the log starts on the right', (
    tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final RollTrayDrive drive = await _open(tester, locale: const Locale('ar'));
    await _say(tester, drive, 1, 'good_luck');
    expect(tester.getSemantics(_log).label, startsWith('آخر الرسايل: '));
    final Rect line = tester.getRect(
      find.byKey(const Key('game-message-log-line-0')),
    );
    final Rect leave = tester.getRect(
      find.byKey(const Key('game-screen-appbar-leave')),
    );
    expect(line.right, lessThanOrEqualTo(leave.left + 1));
    expect(line.right, greaterThan(leave.left - 16));
    handle.dispose();
    await releaseGame(tester, drive);
  });

  testWidgets('a seat this phone muted stays out of the log', (tester) async {
    final RollTrayDrive drive = await _open(tester);
    await pushRaw(
      tester,
      drive,
      c749Frame(
        type: 'voice_state',
        data: <String, Object?>{
          'pairs': <Map<String, Object?>>[
            <String, Object?>{'from': 1, 'to': 0, 'state': 'accepted'},
          ],
          'mic_on': const <int>[1],
          'unavailable': const <int>[],
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await _say(tester, drive, 1, 'good_luck');
    await _say(tester, drive, 2, 'nice');
    expect(_lines(tester).first, startsWith('Bob: '));
    await tester.tap(find.byKey(const Key('voice-mute-1')));
    await tester.pump();
    final List<String> lines = _lines(tester);
    expect(lines, hasLength(1));
    expect(lines.single, startsWith('Cara: '));
    await releaseGame(tester, drive);
  });

  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    testWidgets('${locale.languageCode}: the log runs up to the sound button '
        'and never under it', (tester) async {
      final RollTrayDrive drive = await _open(tester, locale: locale);
      await _say(tester, drive, 1, 'hi');
      final Rect log = tester.getRect(
        find.byKey(const Key('game-message-log-layer')),
      );
      final Rect sound = tester.getRect(
        find.byKey(const Key('game-sound-toggle')),
      );
      // The sound button is the only header button at the end of the band on
      // a live table: quick messages and the mic sit in the table's corner.
      final double gap = locale.languageCode == 'ar'
          ? log.left - sound.right
          : sound.left - log.right;
      expect(gap, greaterThanOrEqualTo(-0.5));
      expect(gap, lessThanOrEqualTo(kSpace1 + 0.5));
      await releaseGame(tester, drive);
    });
  }
}
