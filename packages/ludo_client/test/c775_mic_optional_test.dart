// Order 775 (issue #313): the microphone is optional hardware. Two halves:
// readMicrophonePresent() over the real 'app.fayad.ludo/app' channel name
// with a mocked platform side, and a real GameScreen over a real
// RoomController that draws no mic button when the device has no microphone.
// An unknown answer must never hide the button on a device that has a mic.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/mic_hardware.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/fake_voice_engine.dart';
import 'support/roll_tray_harness.dart';

const MethodChannel _channel = MethodChannel('app.fayad.ludo/app');

/// What the platform side answered, and every method name it was asked.
class _Platform {
  _Platform(this.answer);

  final Future<Object?> Function() answer;
  final List<String> asked = <String>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (MethodCall call) {
          asked.add(call.method);
          return answer();
        });
  }
}

void _removePlatform() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);
}

Future<bool> _read(Future<Object?> Function()? answer) async {
  if (answer == null) {
    _removePlatform();
  } else {
    _Platform(answer).install();
  }
  final bool got = await readMicrophonePresent();
  _removePlatform();
  return got;
}

final Finder _mic = find.byKey(const Key('voice-mic-button'));
final Finder _micLine = find.byKey(const Key('voice-mic-line-muted'));

class _Open {
  _Open(this.tester, this.drive);

  final WidgetTester tester;
  final RollTrayDrive drive;

  Future<void> voiceState() async {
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

  Future<void> settle() async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> done() => releaseGame(tester, drive);
}

Future<_Open> _open(
  WidgetTester tester, {
  required Future<bool> Function()? microphonePresent,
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
    ],
    mySeat: 0,
    players: 2,
    gameId: 'c775-game-1',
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
          microphonePresent: microphonePresent,
        ),
      ),
      locale: locale,
      disableAnimations: true,
    ),
  );
  await tester.pump();
  await tester.pump();
  return _Open(tester, drive);
}

void main() {
  group('readMicrophonePresent', () {
    tearDown(_removePlatform);

    testWidgets('a false answer is false', (tester) async {
      final _Platform p = _Platform(() async => false)..install();
      expect(await readMicrophonePresent(), isFalse, reason: 'answer false');
      expect(p.asked, <String>['hasMicrophone']);
    });

    testWidgets('a true answer is true', (tester) async {
      final _Platform p = _Platform(() async => true)..install();
      expect(await readMicrophonePresent(), isTrue, reason: 'answer true');
      expect(p.asked, <String>['hasMicrophone']);
    });

    testWidgets('an answer that is not a bool is true', (tester) async {
      for (final Object? odd in <Object?>[
        null,
        0,
        1,
        'false',
        'no',
        <Object?>[false],
        <String, Object?>{'present': false},
      ]) {
        expect(
          await _read(() async => odd),
          isTrue,
          reason: 'non-bool answer ${odd.runtimeType} $odd must read as true',
        );
      }
    });

    testWidgets('a PlatformException is true', (tester) async {
      expect(
        await _read(
          () async => throw PlatformException(code: 'x', message: 'broken'),
        ),
        isTrue,
        reason: 'PlatformException must read as true',
      );
    });

    testWidgets('no platform side at all (MissingPluginException) is true', (
      tester,
    ) async {
      _removePlatform();
      // The engine answers an unhandled channel on the real event loop, which
      // the fake-async zone of testWidgets never reaches.
      final bool? got = await tester.runAsync(readMicrophonePresent);
      expect(
        got,
        isTrue,
        reason: 'no handler on the channel must read as true',
      );
    });
  });

  group('GameScreen', () {
    testWidgets('no microphone: the button and its line are not drawn', (
      tester,
    ) async {
      final _Open o = await _open(tester, microphonePresent: () async => false);
      await o.voiceState();
      await o.settle();
      expect(
        _mic,
        findsNothing,
        reason: 'microphonePresent answered false: the mic button must go',
      );
      expect(_micLine, findsNothing, reason: 'its muted line must go too');
      await o.done();
    });

    testWidgets('a microphone: the button is drawn', (tester) async {
      final _Open o = await _open(tester, microphonePresent: () async => true);
      await o.voiceState();
      await o.settle();
      expect(
        _mic,
        findsOneWidget,
        reason: 'microphonePresent answered true: the mic button must show',
      );
      expect(_micLine, findsOneWidget);
      await o.done();
    });

    testWidgets('the answer arrives before the voice_state: still no button', (
      tester,
    ) async {
      final _Open o = await _open(tester, microphonePresent: () async => false);
      await o.settle();
      await o.voiceState();
      expect(_mic, findsNothing, reason: 'false answer, then voice_state');
      await o.done();
    });

    testWidgets('pending answer: the button shows, then goes on false', (
      tester,
    ) async {
      final Completer<bool> answer = Completer<bool>();
      int calls = 0;
      final _Open o = await _open(
        tester,
        microphonePresent: () {
          calls++;
          return answer.future;
        },
      );
      await o.voiceState();
      expect(
        _mic,
        findsOneWidget,
        reason: 'until the platform answers the button is assumed present',
      );
      answer.complete(false);
      await o.settle();
      expect(_mic, findsNothing, reason: 'completed false: the button goes');
      expect(_micLine, findsNothing);
      expect(calls, 1, reason: 'the answer is read once, in initState');
      await o.done();
    });

    testWidgets('pending answer: the button stays on true', (tester) async {
      final Completer<bool> answer = Completer<bool>();
      final _Open o = await _open(
        tester,
        microphonePresent: () => answer.future,
      );
      await o.voiceState();
      expect(_mic, findsOneWidget);
      answer.complete(true);
      await o.settle();
      expect(_mic, findsOneWidget, reason: 'completed true: the button stays');
      await o.done();
    });

    testWidgets('the answer is asked once, not on every rebuild', (
      tester,
    ) async {
      int calls = 0;
      final _Open o = await _open(
        tester,
        microphonePresent: () async {
          calls++;
          return true;
        },
      );
      await o.voiceState();
      await o.voiceState();
      await o.settle();
      expect(calls, 1, reason: 'asked $calls times across rebuilds');
      await o.done();
    });

    for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
      testWidgets('no microphone, locale ${locale.languageCode}: no button', (
        tester,
      ) async {
        final _Open o = await _open(
          tester,
          microphonePresent: () async => false,
          locale: locale,
        );
        await o.voiceState();
        await o.settle();
        expect(
          _mic,
          findsNothing,
          reason: 'locale ${locale.languageCode}: false answer hides the mic',
        );
        expect(_micLine, findsNothing);
        await o.done();
      });
    }

    testWidgets('default source (null) reads the real channel', (tester) async {
      final _Platform p = _Platform(() async => false)..install();
      addTearDown(_removePlatform);
      final _Open o = await _open(tester, microphonePresent: null);
      await o.voiceState();
      await o.settle();
      expect(p.asked, contains('hasMicrophone'));
      expect(_mic, findsNothing, reason: 'the channel said false');
      await o.done();
    });
  });
}
