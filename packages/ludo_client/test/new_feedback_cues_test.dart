// Tests for the three X-A11Y-1 game event cues: enter, six, and timerLow.
// Covers PlatformFeedbackService channel gating and GameScreen wiring in both
// normal motion and reduced motion, verifying each cue fires only on the device
// of the seat it concerns.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/board.dart'
    show kTokenStepDuration, kTokenStepDurationReduced;
import 'package:ludo_client/src/feedback.dart';

import 'support/c468_harness.dart';
import 'support/roll_tray_harness.dart';

const MethodChannel _channel = MethodChannel('app.fayad.ludo/feedback');

List<String> _recordChannel() {
  final List<String> calls = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (MethodCall call) async {
        calls.add('${call.method}:${(call.arguments as Map)['id']}');
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );
  return calls;
}

Map<String, Object?> _timedTurn({
  required int seat,
  required int deadlineMs,
  int? segmentMs,
  int k = 0,
}) => <String, Object?>{
  'seat': seat,
  'phase': 'await_roll',
  'deadline_ms': deadlineMs,
  'k': k,
  'segment_ms': ?segmentMs,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlatformFeedbackService: enter, six, timerLow follow home', () {
    for (final (FeedbackCue cue, String id) in <(FeedbackCue, String)>[
      (FeedbackCue.enter, 'enter'),
      (FeedbackCue.six, 'six'),
      (FeedbackCue.timerLow, 'timer_low'),
    ]) {
      test('$id plays haptic and sound when both switches are on', () async {
        final List<String> calls = _recordChannel();
        final PlatformFeedbackService service = PlatformFeedbackService(
          FeedbackSettings.forTest(),
          _channel,
        );
        addTearDown(service.dispose);

        service.play(cue);
        await pumpEventQueue();

        expect(
          calls..sort(),
          equals(<String>['haptic:$id', 'sound:$id']),
          reason: '$id must send haptic and sound once each; got $calls',
        );
      });

      test('$id honours sound-only and haptics-only switches', () async {
        final List<String> calls = _recordChannel();
        final PlatformFeedbackService soundOnly = PlatformFeedbackService(
          FeedbackSettings.forTest(haptics: false, sound: true),
          _channel,
        );
        addTearDown(soundOnly.dispose);
        soundOnly.play(cue);
        await pumpEventQueue();
        expect(calls, equals(<String>['sound:$id']));

        calls.clear();
        final PlatformFeedbackService hapticOnly = PlatformFeedbackService(
          FeedbackSettings.forTest(haptics: true, sound: false),
          _channel,
        );
        addTearDown(hapticOnly.dispose);
        hapticOnly.play(cue);
        await pumpEventQueue();
        expect(calls, equals(<String>['haptic:$id']));
      });

      test('$id is not throttled', () async {
        final List<String> calls = _recordChannel();
        final PlatformFeedbackService service = PlatformFeedbackService(
          FeedbackSettings.forTest(),
          _channel,
        );
        addTearDown(service.dispose);

        service.play(cue);
        service.play(cue);
        await pumpEventQueue();

        expect(
          calls.where((String c) => c == 'sound:$id'),
          hasLength(2),
          reason: '$id must not be throttled; got $calls',
        );
      });
    }
  });

  group('GameScreen: FeedbackCue.enter', () {
    for (final bool reduced in <bool>[false, true]) {
      testWidgets(
        'my token leaving the yard (-1 -> 0) plays enter on landing '
        '(reduced=$reduced)',
        (WidgetTester tester) async {
          phoneSurface(tester);
          final RollTrayDrive drive = await mountScreen(
            tester,
            turn: awaitRollTurn(0),
            seats: pairSeats(mySeat: 0),
            disableAnimations: reduced,
          );
          final Scn s = Scn('enter reduced=$reduced', tester, drive);
          try {
            await s.push('moved', movedFrame(0, 0, -1, 0));
            expect(
              s.count(FeedbackCue.enter),
              0,
              reason: s.why('enter is held until the token lands on square 0'),
            );
            await s.pump(
              reduced ? kTokenStepDurationReduced : kTokenStepDuration,
            );
            expect(
              s.count(FeedbackCue.enter),
              1,
              reason: s.why('enter plays once when my token lands on square 0'),
            );
          } finally {
            await releaseGame(tester, drive);
          }
        },
      );
    }

    testWidgets("another seat's token leaving its yard never plays enter", (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: awaitRollTurn(2),
        seats: pairSeats(mySeat: 0),
      );
      final Scn s = Scn('opponent enter', tester, drive);
      try {
        await s.push('moved', movedFrame(2, 0, -1, 0));
        await s.pump(kTokenStepDuration * 2);
        expect(
          s.count(FeedbackCue.enter),
          0,
          reason: s.why('enter fires only on the device of the moving seat'),
        );
      } finally {
        await releaseGame(tester, drive);
      }
    });

    testWidgets('my normal track move (0 -> 4) never plays enter', (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: awaitRollTurn(0),
        seats: pairSeats(mySeat: 0, mine: const <int>[0, -1, -1, -1]),
      );
      final Scn s = Scn('track move not enter', tester, drive);
      try {
        await s.push('moved', movedFrame(0, 0, 0, 4));
        await s.pump(kTokenStepDuration * 5);
        expect(
          s.count(FeedbackCue.enter),
          0,
          reason: s.why('moving from square 0 to 4 is not a yard exit'),
        );
      } finally {
        await releaseGame(tester, drive);
      }
    });
  });

  group('GameScreen: FeedbackCue.six', () {
    for (final bool reduced in <bool>[false, true]) {
      testWidgets(
        'my die landing on a live 6 plays six once (reduced=$reduced)',
        (WidgetTester tester) async {
          phoneSurface(tester);
          final RollTrayDrive drive = await mountScreen(
            tester,
            turn: awaitRollTurn(0),
            seats: pairSeats(mySeat: 0, mine: const <int>[0, -1, -1, -1]),
            disableAnimations: reduced,
          );
          final Scn s = Scn('my six reduced=$reduced', tester, drive);
          try {
            await s.push(
              'rolled',
              rolledFrame(0, 6, 1, legal: const <int>[0]),
            );
            expect(
              s.count(FeedbackCue.six),
              1,
              reason: s.why('rolling a live 6 plays six once'),
            );
          } finally {
            await releaseGame(tester, drive);
          }
        },
      );
    }

    testWidgets('my owed 6 on a roll queue plays six once', (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: awaitRollTurn(0),
        seats: pairSeats(mySeat: 0),
      );
      final Scn s = Scn('my owed six', tester, drive);
      try {
        await s.push(
          'rolled',
          rolledFrame(0, 6, 1, legal: const <int>[], queue: const <int>[6]),
        );
        expect(
          s.count(FeedbackCue.six),
          1,
          reason: s.why('an owed 6 is a live roll and plays six once'),
        );
      } finally {
        await releaseGame(tester, drive);
      }
    });

    testWidgets('my dead 6 (noMove) does not play six', (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: awaitRollTurn(0),
        seats: pairSeats(mySeat: 0),
      );
      final Scn s = Scn('my dead six', tester, drive);
      try {
        await s.push('rolled', rolledFrame(0, 6, 1, legal: const <int>[]));
        expect(
          s.count(FeedbackCue.noMove),
          1,
          reason: s.why('fixture: dead roll triggers noMove'),
        );
        expect(
          s.count(FeedbackCue.six),
          0,
          reason: s.why('a dead or voided 6 must not play six'),
        );
      } finally {
        await releaseGame(tester, drive);
      }
    });

    testWidgets('my roll of 4 and an opponent roll of 6 never play six', (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: awaitRollTurn(0),
        seats: pairSeats(mySeat: 0, mine: const <int>[0, -1, -1, -1]),
      );
      final Scn s = Scn('non-six and opponent six', tester, drive);
      try {
        await s.push('rolled', rolledFrame(0, 4, 1, legal: const <int>[0]));
        await s.push('turn', turnFrame(2));
        await s.push('rolled', rolledFrame(2, 6, 2, legal: const <int>[0]));
        await s.pump(const Duration(seconds: 1));
        expect(
          s.count(FeedbackCue.six),
          0,
          reason: s.why('only my own 6 plays six'),
        );
      } finally {
        await releaseGame(tester, drive);
      }
    });
  });

  group('GameScreen: FeedbackCue.timerLow', () {
    for (final bool reduced in <bool>[false, true]) {
      testWidgets(
        'my 45 s turn plays timerLow at 10, 3, 2, 1 s (reduced=$reduced)',
        (WidgetTester tester) async {
          phoneSurface(tester);
          final RollTrayDrive drive = await mountScreen(
            tester,
            turn: _timedTurn(seat: 0, deadlineMs: 12000),
            seats: pairSeats(mySeat: 0),
            disableAnimations: reduced,
          );
          final Scn s = Scn('timerLow normal reduced=$reduced', tester, drive);
          try {
            // 12 -> 11: silent.
            await s.pump(const Duration(seconds: 1));
            expect(s.count(FeedbackCue.timerLow), 0, reason: s.why('at 11 s'));

            // 11 -> 10: warning mark fires once.
            await s.pump(const Duration(seconds: 1));
            expect(s.count(FeedbackCue.timerLow), 1, reason: s.why('at 10 s'));

            // 10 -> 4: stays silent so ticks do not spam.
            for (int i = 0; i < 6; i++) {
              await s.pump(const Duration(seconds: 1));
            }
            expect(s.count(FeedbackCue.timerLow), 1, reason: s.why('at 4 s'));

            // 3, 2, 1: final three seconds each play once.
            await s.pump(const Duration(seconds: 1));
            expect(s.count(FeedbackCue.timerLow), 2, reason: s.why('at 3 s'));
            await s.pump(const Duration(seconds: 1));
            expect(s.count(FeedbackCue.timerLow), 3, reason: s.why('at 2 s'));
            await s.pump(const Duration(seconds: 1));
            expect(s.count(FeedbackCue.timerLow), 4, reason: s.why('at 1 s'));

            // 1 -> 0: time up, no extra timerLow.
            await s.pump(const Duration(seconds: 1));
            expect(s.count(FeedbackCue.timerLow), 4, reason: s.why('at 0 s'));
          } finally {
            await releaseGame(tester, drive);
          }
        },
      );
    }

    testWidgets('my short 10 s segment plays timerLow at 3, 2, 1 only', (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: _timedTurn(seat: 0, deadlineMs: 5000, segmentMs: 10000),
        seats: pairSeats(mySeat: 0),
      );
      final Scn s = Scn('timerLow short clock', tester, drive);
      try {
        // 5 -> 4: silent.
        await s.pump(const Duration(seconds: 1));
        expect(s.count(FeedbackCue.timerLow), 0, reason: s.why('at 4 s'));

        // 4 -> 3 -> 2 -> 1: three ticks.
        await s.pump(const Duration(seconds: 1));
        await s.pump(const Duration(seconds: 1));
        await s.pump(const Duration(seconds: 1));
        expect(s.count(FeedbackCue.timerLow), 3, reason: s.why('at 3, 2, 1 s'));
      } finally {
        await releaseGame(tester, drive);
      }
    });

    testWidgets("another seat's low countdown never plays timerLow", (
      WidgetTester tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        turn: _timedTurn(seat: 2, deadlineMs: 12000),
        seats: pairSeats(mySeat: 0),
      );
      final Scn s = Scn('opponent timerLow', tester, drive);
      try {
        for (int i = 0; i < 12; i++) {
          await s.pump(const Duration(seconds: 1));
        }
        expect(
          s.count(FeedbackCue.timerLow),
          0,
          reason: s.why('timerLow plays only on my own turn'),
        );
      } finally {
        await releaseGame(tester, drive);
      }
    });
  });
}
