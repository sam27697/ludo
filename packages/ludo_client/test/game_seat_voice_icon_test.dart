// One voice icon per opponent seat: a speaker while this phone hears them
// (a tap mutes), a crossed speaker while muted (a tap unmutes), a crossed
// ear after "Not now" (a tap allows, the undo), an ear with a dot while they
// ask. Never two icons on one seat; muted outranks "Not now".

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/fake_voice_engine.dart';
import 'support/roll_tray_harness.dart';

Finder _controlsOf(int seat) => find.byWidgetPredicate(
  (Widget w) =>
      w.key == Key('voice-mute-$seat') || w.key == Key('voice-allow-$seat'),
);

class _T {
  _T(this.tester, this.drive);

  final WidgetTester tester;
  final RollTrayDrive drive;

  Future<void> raw(String text) async {
    await pushRaw(tester, drive, text);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> pairs(List<(int, int, String)> pairs) => raw(
    c749Frame(
      type: 'voice_state',
      data: <String, Object?>{
        'pairs': <Map<String, Object?>>[
          for (final (int from, int to, String state) in pairs)
            <String, Object?>{'from': from, 'to': to, 'state': state},
        ],
        'mic_on': const <int>[1],
        'unavailable': const <int>[],
      },
    ),
  );

  Future<void> tap(Finder finder) async {
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  List<Map<String, Object?>> sent(String type, int from) =>
      <Map<String, Object?>>[
        for (final String text in drive.transport.sentRaw.skip(from))
          if (frameType(text) == type)
            (jsonDecode(text) as Map<String, Object?>)['d']!
                as Map<String, Object?>,
      ];

  int get mark => drive.transport.sentRaw.length;
}

Future<_T> _open(WidgetTester tester, {bool reduced = true}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  phoneSurface(tester);
  final RollTrayDrive drive = await connectPlaying(
    tester,
    turn: awaitRollTurn(1),
    seats: <Map<String, Object?>>[
      seatJson(0, name: 'Sam'),
      seatJson(1, name: 'Bob'),
    ],
    mySeat: 0,
    players: 2,
    gameId: 'seat-voice-1',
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
      disableAnimations: reduced,
    ),
  );
  await tester.pump();
  await tester.pump();
  return _T(tester, drive);
}

void main() {
  testWidgets('listening: one speaker, a tap mutes; muted: crossed, a tap '
      'unmutes', (tester) async {
    final _T t = await _open(tester);
    await t.pairs(const <(int, int, String)>[(1, 0, 'accepted')]);
    expect(_controlsOf(1), findsOneWidget);
    expect(find.byKey(const Key('voice-mute-1-off')), findsOneWidget);
    int from = t.mark;
    await t.tap(find.byKey(const Key('voice-mute-1')));
    expect(t.sent('voice_mute', from), <Map<String, Object?>>[
      <String, Object?>{'seat': 1, 'on': true},
    ]);
    expect(_controlsOf(1), findsOneWidget);
    expect(find.byKey(const Key('voice-mute-1-on')), findsOneWidget);
    from = t.mark;
    await t.tap(find.byKey(const Key('voice-mute-1')));
    expect(t.sent('voice_mute', from), <Map<String, Object?>>[
      <String, Object?>{'seat': 1, 'on': false},
    ]);
    await releaseGame(tester, t.drive);
  });

  testWidgets('"Not now" leaves one crossed ear on the seat; one tap on it '
      'allows them (the undo)', (tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final _T t = await _open(tester);
    await t.pairs(const <(int, int, String)>[(1, 0, 'asked')]);
    await t.raw(
      c749Frame(type: 'voice_ask', data: <String, Object?>{'from': 1}),
    );
    expect(find.byKey(const Key('voice-seat-asking-dot')), findsOneWidget);
    await t.tap(find.byKey(const Key('voice-ask-not-now')));
    await t.pairs(const <(int, int, String)>[(1, 0, 'declined')]);
    expect(_controlsOf(1), findsOneWidget, reason: 'one icon, never two');
    final Finder allow = find.byKey(const Key('voice-allow-1'));
    expect(allow, findsOneWidget);
    expect(find.byIcon(Icons.hearing_disabled_rounded), findsOneWidget);
    expect(tester.getSemantics(allow).label, contains('Allow Bob'));
    final int from = t.mark;
    await t.tap(allow);
    expect(t.sent('voice_answer', from), <Map<String, Object?>>[
      <String, Object?>{'from': 1, 'accept': true},
    ]);
    await t.pairs(const <(int, int, String)>[(1, 0, 'accepted')]);
    expect(find.byKey(const Key('voice-mute-1-off')), findsOneWidget);
    handle.dispose();
    await releaseGame(tester, t.drive);
  });

  testWidgets('muted outranks "Not now": unmuting goes back to the crossed '
      'ear', (tester) async {
    final _T t = await _open(tester);
    await t.pairs(const <(int, int, String)>[(1, 0, 'none')]);
    await t.tap(find.byKey(const Key('voice-mute-1')));
    await t.pairs(const <(int, int, String)>[(1, 0, 'declined')]);
    expect(_controlsOf(1), findsOneWidget);
    expect(find.byKey(const Key('voice-mute-1-on')), findsOneWidget);
    await t.tap(find.byKey(const Key('voice-mute-1')));
    expect(find.byKey(const Key('voice-allow-1')), findsOneWidget);
    expect(find.byIcon(Icons.hearing_disabled_rounded), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('voice-allow-1'))).width,
      greaterThanOrEqualTo(48),
    );
    await releaseGame(tester, t.drive);
  });

  testWidgets('motion on: the icon swells once after "Not now", inside '
      '900 ms', (tester) async {
    final _T t = await _open(tester, reduced: false);
    await t.pairs(const <(int, int, String)>[(1, 0, 'asked')]);
    await t.raw(
      c749Frame(type: 'voice_ask', data: <String, Object?>{'from': 1}),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('voice-ask-not-now')));
    await tester.pump();
    await t.pairs(const <(int, int, String)>[(1, 0, 'declined')]);
    final Finder scale = find.ancestor(
      of: find.byKey(const Key('voice-allow-1')),
      matching: find.byType(Transform),
    );
    expect(scale, findsWidgets);
    await tester.pump(const Duration(milliseconds: 700));
    final Matrix4 settled = tester.widget<Transform>(scale.first).transform;
    expect(settled.getMaxScaleOnAxis(), closeTo(1, 0.01));
    await releaseGame(tester, t.drive);
  });
}
