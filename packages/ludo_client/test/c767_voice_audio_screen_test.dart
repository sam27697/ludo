// Screen proof for order 767 (X250 in-room voice, the audio half). A real
// GameScreen over a real RoomController on FakeTransport, with a fake voice
// engine in place of WebRTC: every frame this phone sends is read back off
// the transport, every peer connection call off the engine.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/voice_consent.dart';
import 'package:ludo_client/src/voice_engine.dart';
import 'package:ludo_client/src/voice_session.dart' show kVoiceRestartAfter;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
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

const VoiceLink _to1 = VoiceLink(remote: 1, sending: true);
const VoiceLink _to3 = VoiceLink(remote: 3, sending: true);
const VoiceLink _from1 = VoiceLink(remote: 1, sending: false);

class _V {
  _V(this.tester, this.drive, this.engine);

  final WidgetTester tester;
  final RollTrayDrive drive;
  final FakeVoiceEngine engine;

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
  }) => raw(
    c749Frame(
      type: 'voice_state',
      data: <String, Object?>{
        'pairs': <Map<String, Object?>>[
          for (final (int from, int to, String state) in pairs)
            <String, Object?>{'from': from, 'to': to, 'state': state},
        ],
        'mic_on': micOn,
        'unavailable': const <int>[],
      },
    ),
  );

  Future<void> sig(int from, String kind, String payload) => raw(
    c749Frame(
      type: 'voice_sig',
      data: <String, Object?>{
        'from': from,
        'to': _me,
        'kind': kind,
        'payload': payload,
      },
    ),
  );

  /// Answers the newest `voice_ice` request with TURN credentials.
  Future<void> answerIce() async {
    final Map<String, Object?> ask = framesSince(0, 'voice_ice').last;
    await raw(
      c749Frame(
        type: 'voice_ice',
        re: ask['id']! as String,
        data: <String, Object?>{
          'urls': <String>['turn:turn.example:3478?transport=udp'],
          'username': '1700000000:abc',
          'credential': 'c2VjcmV0',
          'ttl': 600,
        },
      ),
    );
  }

  Future<void> tap(Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> tapMic() => tap(_mic);

  int cues(FeedbackCue cue) => cueCount(drive.feedback, cue);

  Future<void> done() => releaseGame(tester, drive);
}

Future<_V> _open(
  WidgetTester tester, {
  int players = 3,
  bool voiceClient = true,
  bool reduced = true,
  Locale locale = const Locale('en'),
  FakeVoiceEngine? engine,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  phoneSurface(tester);
  final FakeVoiceEngine fake = engine ?? FakeVoiceEngine();
  final RollTrayDrive drive = await connectPlaying(
    tester,
    turn: awaitRollTurn(1),
    seats: _seats(players),
    mySeat: _me,
    players: players,
    gameId: 'c767-game-1',
  );
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: drive.feedback,
        child: GameScreen(
          controller: drive.controller,
          voiceClientEnabled: voiceClient,
          voiceEngine: fake,
        ),
      ),
      locale: locale,
      disableAnimations: reduced,
    ),
  );
  await tester.pump();
  await tester.pump();
  return _V(tester, drive, fake);
}

final Finder _mic = find.byKey(const Key('voice-mic-button'));
Finder _line(String id) => find.byKey(Key('voice-mic-line-$id'));

void main() {
  testWidgets('the mic stays behind the client flag', (tester) async {
    expect(kVoiceClientEnabled, isTrue);
    final _V v = await _open(tester, voiceClient: false);
    await v.voiceState();
    expect(_mic, findsNothing);
    expect(v.engine.openMicCalls, 0);
    await v.done();
  });

  testWidgets('off: the permanent muted line, a crossed mic, the TalkBack '
      'label', (tester) async {
    final _V v = await _open(tester);
    expect(_mic, findsNothing, reason: 'no mic without a voice_state');
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    expect(_mic, findsOneWidget);
    expect(find.byKey(const Key('voice-mic-off')), findsOneWidget);
    expect(_line('muted'), findsOneWidget);
    expect(find.text('You are muted, nobody can hear you'), findsOneWidget);
    expect(tester.getSemantics(_mic).label, 'Talk by voice');
    expect(v.engine.openMicCalls, 0, reason: 'the mic opens only on a tap');
    await v.done();
  });

  testWidgets('tap: the line shows before the system prompt, then '
      'voice_talk and voice_mic go, voice_on plays', (tester) async {
    final FakeVoiceEngine engine = FakeVoiceEngine()
      ..promptOpen = Completer<void>();
    final _V v = await _open(tester, engine: engine);
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    final int from = v.sent;
    await v.tapMic();
    expect(engine.openMicCalls, 1);
    expect(_line('beforePrompt'), findsOneWidget);
    expect(v.voiceTypesSince(from), <String>['voice_talk']);
    expect(v.cues(FeedbackCue.voiceOn), 0);

    // A second tap while the prompt is up asks nothing more.
    await v.tapMic();
    expect(engine.openMicCalls, 1);

    engine.promptOpen!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(v.voiceTypesSince(from), <String>['voice_talk', 'voice_mic']);
    expect(v.dataSince(from, 'voice_mic').single, <String, Object?>{
      'on': true,
    });
    expect(v.cues(FeedbackCue.voiceOn), 1);
    expect(find.byKey(const Key('voice-mic-on')), findsOneWidget);
    expect(tester.getSemantics(_mic).label, 'Turn your mic off');
    expect(
      _line('nobodyYet'),
      findsOneWidget,
      reason: 'on, but nobody accepted: nobody hears it, and it says so',
    );

    final int offFrom = v.sent;
    await v.tapMic();
    expect(v.dataSince(offFrom, 'voice_mic').single, <String, Object?>{
      'on': false,
    });
    expect(v.cues(FeedbackCue.voiceOff), 1);
    expect(engine.micIsOpen, isFalse);
    expect(_line('muted'), findsOneWidget);
    await v.done();
  });

  testWidgets('an accepted listener gets an offer through the controller; '
      'the answer and candidates flow back', (tester) async {
    final _V v = await _open(tester, players: 4);
    v.engine.granted = true;
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'accepted'), (0, 3, 'asked')],
    );
    final int from = v.sent;
    await v.tapMic();
    expect(v.voiceTypesSince(from), <String>[
      'voice_talk',
      'voice_mic',
      'voice_ice',
    ], reason: 'TURN credentials are asked for only when a link is made');
    await v.answerIce();
    expect(v.engine.calls, contains('offer:1'));
    expect(v.engine.calls, isNot(contains('offer:3')), reason: 'not accepted');
    expect(v.engine.iceSeen.last.urls, <String>[
      'turn:turn.example:3478?transport=udp',
    ]);
    expect(v.dataSince(from, 'voice_sig'), <Map<String, Object?>>[
      <String, Object?>{
        'to': 1,
        'kind': 'offer',
        'payload': FakeVoiceEngine.offerSdp(1),
      },
    ]);
    expect(_line('nobodyYet'), findsNothing, reason: 'Bob accepted');

    await v.sig(1, 'answer', FakeVoiceEngine.answerSdp(0));
    expect(v.engine.calls, contains('answered:1'));

    final int iceFrom = v.sent;
    v.engine.emitCandidate(_to1, 'candidate:1 1 udp 1 192.0.2.1 5000 typ host');
    await tester.pump();
    final Map<String, Object?> ice = v.dataSince(iceFrom, 'voice_sig').single;
    expect(ice['to'], 1);
    expect(ice['kind'], 'ice');
    expect(jsonDecode(ice['payload']! as String), <String, Object?>{
      's': true,
      'c': 'candidate:1 1 udp 1 192.0.2.1 5000 typ host',
      'm': '0',
      'i': 0,
    });

    await v.sig(
      1,
      'ice',
      jsonEncode(<String, Object?>{'s': false, 'c': 'candidate:9', 'm': '0'}),
    );
    expect(v.engine.calls, contains('candidate:$_to1:candidate:9'));

    // Dan accepts later: his link is offered then.
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'accepted'), (0, 3, 'accepted')],
      micOn: const <int>[0],
    );
    expect(v.engine.calls, contains('offer:3'));
    expect(v.engine.links, containsAll(<VoiceLink>[_to1, _to3]));
    await v.done();
  });

  testWidgets('VOICE_UNAVAILABLE for voice_ice: host candidates only, never '
      'a public STUN server', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    final Map<String, Object?> ask = v.framesSince(0, 'voice_ice').last;
    await v.raw(
      c749Frame(
        type: 'error',
        re: ask['id']! as String,
        data: <String, Object?>{'code': 'VOICE_UNAVAILABLE', 'message': 'x'},
      ),
    );
    expect(v.engine.calls, contains('offer:1'));
    expect(v.engine.iceSeen.last.urls, isEmpty);
    expect(v.engine.iceSeen.last.iceServers, isEmpty);
    await v.done();
  });

  testWidgets('listener: an offer is answered receive-only; muting the '
      'speaker closes that pair at once', (tester) async {
    final _V v = await _open(tester);
    await v.voiceState(
      pairs: const <(int, int, String)>[(1, 0, 'accepted')],
      micOn: const <int>[1],
    );
    final int from = v.sent;
    await v.sig(1, 'offer', FakeVoiceEngine.offerSdp(0));
    await v.answerIce();
    expect(v.engine.calls, contains('answer:1'));
    expect(v.engine.links, contains(_from1));
    expect(v.engine.openMicCalls, 0, reason: 'hearing never opens the mic');
    expect(v.dataSince(from, 'voice_sig'), <Map<String, Object?>>[
      <String, Object?>{
        'to': 1,
        'kind': 'answer',
        'payload': FakeVoiceEngine.answerSdp(1),
      },
    ]);

    final int muteFrom = v.sent;
    await v.tap(find.byKey(const Key('voice-mute-1')));
    expect(v.engine.links, isNot(contains(_from1)));
    expect(v.engine.calls, contains('close:$_from1'));
    expect(v.dataSince(muteFrom, 'voice_mute'), <Map<String, Object?>>[
      <String, Object?>{'seat': 1, 'on': true},
    ]);

    // A later offer from a muted speaker is not answered.
    final int after = v.sent;
    await v.sig(1, 'offer', FakeVoiceEngine.offerSdp(0));
    expect(v.dataSince(after, 'voice_sig'), isEmpty);
    expect(v.engine.links, isEmpty);
    await v.done();
  });

  testWidgets('speaker: the listener muting me (voice_state reads asked) '
      'closes my link to them', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    await v.answerIce();
    expect(v.engine.links, contains(_to1));
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'asked')],
      micOn: const <int>[0],
    );
    expect(v.engine.links, isEmpty);
    expect(v.engine.calls, contains('close:$_to1'));
    expect(v.engine.micIsOpen, isTrue, reason: 'my mic stays as I left it');
    await v.done();
  });

  testWidgets('the app going to the background closes every link and the '
      'mic', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'accepted'), (1, 0, 'accepted')],
      micOn: const <int>[1],
    );
    await v.tapMic();
    await v.answerIce();
    await v.sig(1, 'offer', FakeVoiceEngine.offerSdp(0));
    expect(v.engine.links, containsAll(<VoiceLink>[_to1, _from1]));

    final int from = v.sent;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(v.engine.links, isEmpty);
    expect(v.engine.micIsOpen, isFalse);
    expect(v.engine.closeAllCalls, greaterThanOrEqualTo(1));
    expect(v.dataSince(from, 'voice_mic'), <Map<String, Object?>>[
      <String, Object?>{'on': false},
    ]);

    // Back in front: nothing reopens until a tap; offers are heard again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(v.engine.micIsOpen, isFalse);
    expect(_line('muted'), findsOneWidget);
    await v.sig(1, 'offer', FakeVoiceEngine.offerSdp(0));
    expect(v.engine.links, contains(_from1));
    await v.done();
  });

  testWidgets('a dropped socket closes every link and the mic', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    await v.answerIce();
    expect(v.engine.links, contains(_to1));
    v.drive.transport.endFromFarSide();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(v.engine.links, isEmpty);
    expect(v.engine.micIsOpen, isFalse);
    await v.done();
  });

  testWidgets('network switch: one ICE restart, then the mic goes off with '
      'the line saying so', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    await v.answerIce();
    final int from = v.sent;
    v.engine.emitState(_to1, VoiceLinkState.failed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(v.engine.calls, contains('restart:1'));
    expect(v.dataSince(from, 'voice_sig'), <Map<String, Object?>>[
      <String, Object?>{
        'to': 1,
        'kind': 'offer',
        'payload': FakeVoiceEngine.offerSdp(1, restart: true),
      },
    ]);

    final int second = v.sent;
    v.engine.emitState(_to1, VoiceLinkState.failed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      v.engine.calls.where((String c) => c.startsWith('restart')),
      hasLength(1),
      reason: 'one restart only',
    );
    expect(v.engine.links, isEmpty);
    expect(v.engine.micIsOpen, isFalse);
    expect(v.dataSince(second, 'voice_mic'), <Map<String, Object?>>[
      <String, Object?>{'on': false},
    ]);
    expect(_line('lost'), findsOneWidget);
    expect(find.text('The connection changed, your mic is off'), findsOne);
    await v.done();
  });

  testWidgets('a listener who drops and comes back is sent to again, even '
      'after their link gave up, with no tap on the mic', (tester) async {
    final _V v = await _open(tester, players: 4);
    v.engine.granted = true;
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'accepted'), (0, 3, 'accepted')],
      micOn: const <int>[0],
    );
    await v.tapMic();
    await v.answerIce();
    expect(v.engine.links, containsAll(<VoiceLink>[_to1, _to3]));

    // Dan's phone drops: his link fails, the one restart finds nobody and
    // fails too, before the server says he is gone.
    for (int i = 0; i < 2; i++) {
      v.engine.emitState(_to3, VoiceLinkState.failed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(v.engine.links, isNot(contains(_to3)));
    expect(v.engine.micIsOpen, isTrue, reason: 'Bob still hears me');
    await v.drive.push(tester, 'presence', <String, Object?>{
      'seat': 3,
      'connected': false,
    });

    final int back = v.sent;
    final int offersBefore = v.engine.calls
        .where((String c) => c == 'offer:3')
        .length;
    await v.drive.push(tester, 'presence', <String, Object?>{
      'seat': 3,
      'connected': true,
    });
    await tester.pump(const Duration(milliseconds: 300));
    if (v.framesSince(back, 'voice_ice').isNotEmpty) {
      await v.answerIce();
    }
    expect(
      v.engine.calls.where((String c) => c == 'offer:3'),
      hasLength(offersBefore + 1),
      reason: 'a fresh offer, not a restart, once Dan is back',
    );
    expect(v.engine.links, contains(_to3));
    expect(
      v.dataSince(back, 'voice_sig'),
      contains(
        equals(<String, Object?>{
          'to': 3,
          'kind': 'offer',
          'payload': FakeVoiceEngine.offerSdp(3),
        }),
      ),
    );
    await v.done();
  });

  testWidgets('a listener the server reports gone loses the link at once, '
      'no restart is tried toward nobody, and the mic stays on', (
    tester,
  ) async {
    final _V v = await _open(tester, players: 4);
    v.engine.granted = true;
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'accepted'), (0, 3, 'accepted')],
      micOn: const <int>[0],
    );
    await v.tapMic();
    await v.answerIce();
    await v.drive.push(tester, 'presence', <String, Object?>{
      'seat': 3,
      'connected': false,
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(v.engine.links, isNot(contains(_to3)));
    expect(v.engine.links, contains(_to1));
    v.engine.emitState(_to3, VoiceLinkState.failed);
    await tester.pump(const Duration(seconds: 4));
    expect(
      v.engine.calls.where((String c) => c.startsWith('restart')),
      isEmpty,
    );
    expect(v.engine.micIsOpen, isTrue);
    await v.done();
  });

  testWidgets('a second network switch after the link came back gets its '
      'own restart, the mic stays on', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    await v.answerIce();

    // First handover: restart, and the link comes back.
    v.engine.emitState(_to1, VoiceLinkState.failed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    v.engine.emitState(_to1, VoiceLinkState.connected);
    await tester.pump();

    // Second handover in the same game: a new restart, not a give-up.
    final int from = v.sent;
    v.engine.emitState(_to1, VoiceLinkState.failed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      v.engine.calls.where((String c) => c.startsWith('restart')),
      hasLength(2),
    );
    expect(v.dataSince(from, 'voice_sig'), <Map<String, Object?>>[
      <String, Object?>{
        'to': 1,
        'kind': 'offer',
        'payload': FakeVoiceEngine.offerSdp(1, restart: true),
      },
    ]);
    expect(v.dataSince(from, 'voice_mic'), isEmpty);
    expect(v.engine.micIsOpen, isTrue);
    expect(v.engine.links, contains(_to1));
    expect(_line('lost'), findsNothing);
    await v.done();
  });

  testWidgets('a slow drop (disconnected, then 3 s) restarts again after the '
      'link came back', (tester) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    await v.answerIce();

    for (int i = 0; i < 2; i++) {
      v.engine.emitState(_to1, VoiceLinkState.disconnected);
      await tester.pump();
      await tester.pump(kVoiceRestartAfter + const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      v.engine.emitState(_to1, VoiceLinkState.connected);
      await tester.pump();
    }
    expect(
      v.engine.calls.where((String c) => c.startsWith('restart')),
      hasLength(2),
    );
    expect(v.engine.micIsOpen, isTrue);
    await v.done();
  });

  testWidgets('another app takes the mic: it goes off at once, voice_mic '
      'off goes, the line says why, and only a tap opens it again', (
    tester,
  ) async {
    final _V v = await _open(tester);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    await v.answerIce();
    expect(v.engine.micIsOpen, isTrue);
    expect(v.engine.links, contains(_to1));
    final int from = v.sent;
    final int offs = v.cues(FeedbackCue.voiceOff);

    v.engine.emitTaken();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(v.engine.micIsOpen, isFalse);
    expect(v.engine.links.where((VoiceLink l) => l.sending), isEmpty);
    expect(v.dataSince(from, 'voice_mic'), <Map<String, Object?>>[
      <String, Object?>{'on': false},
    ]);
    expect(v.cues(FeedbackCue.voiceOff), offs + 1);
    expect(_line('taken'), findsOneWidget);
    expect(
      find.text('Another app is using the mic, yours is off'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('voice-mic-off')), findsOneWidget);

    // A second report while off changes nothing, and nothing reopens.
    final int quiet = v.sent;
    v.engine.emitTaken();
    await tester.pump(const Duration(seconds: 5));
    expect(v.dataSince(quiet, 'voice_mic'), isEmpty);
    expect(v.engine.openMicCalls, 1);

    await v.tapMic();
    expect(v.engine.openMicCalls, 2);
    expect(v.engine.micIsOpen, isTrue);
    await v.done();
  });

  testWidgets('another app takes the mic: the line reads in Arabic', (
    tester,
  ) async {
    final _V v = await _open(tester, locale: const Locale('ar'));
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'accepted')]);
    await v.tapMic();
    v.engine.emitTaken();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('تطبيق تاني عم يستعمل المايك، مايكك تسكّر'),
      findsOneWidget,
    );
    await v.done();
  });

  testWidgets('denied: a line, no voice_mic, and a second tap asks once '
      'more, never in a loop', (tester) async {
    final _V v = await _open(tester);
    v.engine.micAnswer = VoiceMicResult.denied;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    final int from = v.sent;
    await v.tapMic();
    expect(_line('denied'), findsOneWidget);
    expect(find.text('No mic allowed, nobody can hear you'), findsOneWidget);
    expect(v.voiceTypesSince(from), <String>['voice_talk']);
    expect(v.cues(FeedbackCue.voiceOn), 0);
    await tester.pump(const Duration(seconds: 5));
    expect(v.engine.openMicCalls, 1, reason: 'no retry on its own');
    await v.tapMic();
    expect(v.engine.openMicCalls, 2);
    expect(v.voiceTypesSince(from), <String>[
      'voice_talk',
    ], reason: 'voice_talk goes once a room');
    await v.done();
  });

  testWidgets('permanently denied: the line points to system settings', (
    tester,
  ) async {
    final _V v = await _open(tester);
    v.engine.micAnswer = VoiceMicResult.deniedForever;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    await v.tapMic();
    expect(_line('deniedForever'), findsOneWidget);
    expect(
      find.text(
        "The mic is off in your phone's settings. Allow it there to talk.",
      ),
      findsOneWidget,
    );
    await v.done();
  });

  testWidgets('motion on: a refused tap shakes the button once, within '
      '900 ms', (tester) async {
    final _V v = await _open(tester, reduced: false);
    v.engine.micAnswer = VoiceMicResult.denied;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    final Offset rest = tester.getTopLeft(_mic);
    await tester.tap(_mic);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final Offset moving = tester.getTopLeft(_mic);
    expect(moving, isNot(rest), reason: 'the shake is under way');
    await tester.pump(const Duration(milliseconds: 820));
    expect(tester.getTopLeft(_mic), rest, reason: 'settled within 900 ms');
    await v.done();
  });

  testWidgets('the level ring follows the input level; reduced motion '
      'draws it still', (tester) async {
    final _V v = await _open(tester, reduced: false);
    v.engine.granted = true;
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    final Finder ring = find.descendant(
      of: find.byKey(const Key('voice-mic-ring')),
      matching: find.byType(CustomPaint),
    );
    expect(ring, findsNothing, reason: 'no ring while off');
    await v.tapMic();
    expect(ring, findsOneWidget);
    final CustomPainter quiet = tester.widget<CustomPaint>(ring).painter!;
    v.engine.setLevel(0.9);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final CustomPainter loud = tester.widget<CustomPaint>(ring).painter!;
    expect(loud.shouldRepaint(quiet), isTrue, reason: 'the ring moved');
    await v.done();

    final _V still = await _open(tester);
    still.engine.granted = true;
    await still.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    await still.tapMic();
    final CustomPainter a = tester.widget<CustomPaint>(ring).painter!;
    still.engine.setLevel(0.9);
    await tester.pump(const Duration(milliseconds: 200));
    final CustomPainter b = tester.widget<CustomPaint>(ring).painter!;
    expect(b.shouldRepaint(a), isFalse, reason: 'reduced motion: still');
    await still.done();
  });

  testWidgets('Arabic, right to left: the muted line and the mic label', (
    tester,
  ) async {
    final _V v = await _open(tester, locale: const Locale('ar'));
    await v.voiceState(pairs: const <(int, int, String)>[(0, 1, 'none')]);
    expect(find.text('المايك مسكّر، ما حدا سامعك'), findsOneWidget);
    expect(tester.getSemantics(_mic).label, 'احكي صوتي');
    expect(
      Directionality.of(tester.element(_line('muted'))),
      TextDirection.rtl,
    );
    v.engine.micAnswer = VoiceMicResult.deniedForever;
    await v.tapMic();
    expect(
      find.text('المايك مسكّر من إعدادات تلفونك. اسمح فيه من هنيك لتحكي.'),
      findsOneWidget,
    );
    await v.done();
  });

  testWidgets('a tap on the line opens the speaker rows', (tester) async {
    final _V v = await _open(tester, players: 4);
    await v.voiceState(
      pairs: const <(int, int, String)>[(0, 1, 'none'), (0, 3, 'none')],
    );
    await v.tap(find.byKey(const Key('voice-mic-line-layer')));
    expect(find.byKey(const Key('voice-row-1')), findsOneWidget);
    expect(find.byKey(const Key('voice-row-3')), findsOneWidget);
    await v.done();
  });
}
