// Widget tests for the five in-game effects in board_effects.dart:
//  * B1 + B2 capture impact (shockwave ring, capturer recoil, victim flight
//    arc, yard landing bump, gloat coexistence; the felt cue for both seats
//    stays the existing capturedOther and capturedMe landing cues, so the
//    board itself plays no haptic),
//  * B3 yard gate launch (seat-colour burst and pop-in scale),
//  * B4 home crown snap (crown + glow + home count tick),
//  * B5 six flare (star flare behind own die + light haptic, own seat only),
//  * B13 timer urgency (last 10s pulse + last 3s selection-click haptics,
//    own turn only).
//
// Each effect is exercised in both full motion and reduced motion
// (MediaQuery.disableAnimations), plus Arabic RTL where layout can differ.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/board.dart';
import 'package:ludo_client/src/board_effects.dart';
import 'package:ludo_client/src/capture_gloat.dart'
    show kCaptureGloatSoundDelay;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';

import 'support/roll_tray_harness.dart';

const List<int> _seats = <int>[0, 1, 2, 3];
const double _boardSide = 400;

Map<int, List<int>> _allInYard() => <int, List<int>>{
  for (final int seat in _seats) seat: <int>[-1, -1, -1, -1],
};

class _BoardHost extends StatefulWidget {
  const _BoardHost({super.key, required this.tokens, this.mySeat});

  final Map<int, List<int>> tokens;
  final int? mySeat;

  @override
  State<_BoardHost> createState() => _BoardHostState();
}

class _BoardHostState extends State<_BoardHost> {
  late Map<int, List<int>> _tokens;

  @override
  void initState() {
    super.initState();
    _tokens = widget.tokens;
  }

  void setTokens(Map<int, List<int>> next) {
    setState(() {
      _tokens = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LudoBoard(
      tokens: _tokens,
      seatsInPlay: _seats,
      mySeat: widget.mySeat,
      legal: const <int>{},
    );
  }
}

Widget _boardHarness({
  required GlobalKey<_BoardHostState> hostKey,
  required Map<int, List<int>> tokens,
  int? mySeat,
  bool disableAnimations = false,
  Locale locale = const Locale('en'),
  FeedbackSettings? settings,
}) {
  final Widget host = FeedbackScope(
    settings: settings ?? FeedbackSettings.forTest(),
    service: const NoopFeedbackService(),
    child: _BoardHost(key: hostKey, tokens: tokens, mySeat: mySeat),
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
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: _boardSide,
          height: _boardSide,
          child: Builder(
            builder: (BuildContext context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: disableAnimations),
              child: host,
            ),
          ),
        ),
      ),
    ),
  );
}

List<String> _captureHaptics(WidgetTester tester) {
  final List<String> haptics = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (MethodCall call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        final Object? arg = call.arguments;
        haptics.add(arg is String ? arg : 'vibrate');
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return haptics;
}

double _renderScaleOf(WidgetTester tester, Finder finder) {
  final RenderObject render = tester.renderObject(finder);
  final Matrix4 m = render.getTransformTo(null);
  final double x = m.storage[0];
  final double y = m.storage[1];
  return math.sqrt(x * x + y * y);
}

T _painterUnder<T extends CustomPainter>(WidgetTester tester, Key key) {
  final Iterable<CustomPaint> paints = tester.widgetList<CustomPaint>(
    find.descendant(of: find.byKey(key), matching: find.byType(CustomPaint)),
  );
  for (final CustomPaint paint in paints) {
    final CustomPainter? painter = paint.painter;
    if (painter is T) {
      return painter;
    }
  }
  fail('Expected a $T under $key');
}

Map<String, Object?> _timerTurn({
  required int seat,
  required int deadlineMs,
  int segmentMs = 45000,
}) => <String, Object?>{
  'seat': seat,
  'phase': 'await_roll',
  'deadline_ms': deadlineMs,
  'k': 0,
  'segment_ms': segmentMs,
  'queue': const <int>[],
};

Future<RollTrayDrive> _mountGameScreen(
  WidgetTester tester, {
  int mySeat = 0,
  bool sendSeatAssigned = true,
  Map<String, Object?>? turn,
  List<Map<String, Object?>>? seats,
  bool disableAnimations = false,
  Locale locale = const Locale('en'),
  FeedbackSettings? settings,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final RollTrayDrive drive = await connectPlaying(
    tester,
    mySeat: mySeat,
    sendSeatAssigned: sendSeatAssigned,
    seats: seats,
    turn:
        turn ??
        turnJson(seat: 0, phase: 'await_roll', k: 0, queue: const <int>[]),
  );
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: settings ?? FeedbackSettings.forTest(),
        service: drive.feedback,
        child: GameScreen(controller: drive.controller),
      ),
      locale: locale,
      disableAnimations: disableAnimations,
    ),
  );
  await tester.pump();
  await tester.pump();
  return drive;
}

void main() {
  group('B1 + B2 capture impact', () {
    testWidgets(
      'full motion: shockwave, recoil, visible flight arc and yard bump, '
      'with no haptic from the board itself',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        final GlobalKey<_BoardHostState> hostKey = GlobalKey<_BoardHostState>();
        // Seat 0 progress 5 and seat 1 progress 44 are the same track square.
        final Map<int, List<int>> before = <int, List<int>>{
          0: <int>[3, -1, -1, -1],
          1: <int>[-1, -1, 44, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        };
        await tester.pumpWidget(
          _boardHarness(hostKey: hostKey, tokens: before, mySeat: 0),
        );
        await tester.pump();

        final Offset startVictim = tester.getCenter(
          find.byKey(const Key('token-1-2')),
        );

        hostKey.currentState!.setTokens(<int, List<int>>{
          0: <int>[5, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDuration);
        await tester.pump(kTokenStepDuration);

        // Landing moment: shockwave and recoil appear. The capturer's felt
        // cue is the screen's capturedOther landing cue, not the board's.
        expect(
          find.byKey(const Key('board-capture-shockwave-0-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('board-capture-recoil-0-0')),
          findsOneWidget,
        );
        expect(haptics, isEmpty);

        final CaptureShockwavePainter shock0 =
            _painterUnder<CaptureShockwavePainter>(
              tester,
              const Key('board-capture-shockwave-0-0'),
            );
        expect(shock0.reduced, isFalse);

        // Capturing token starts in recoil (< 1.0 scale) on frame 0.
        final double recoilScale = _renderScaleOf(
          tester,
          find.byKey(const Key('token-0-0')),
        );
        expect(recoilScale, lessThan(0.95));

        // Halfway through flight: victim travels on a visible arc off the line.
        await tester.pump(kCaptureFlightDuration ~/ 2);
        final Offset midVictim = tester.getCenter(
          find.byKey(const Key('token-1-2')),
        );
        final CaptureShockwavePainter shockMid =
            _painterUnder<CaptureShockwavePainter>(
              tester,
              const Key('board-capture-shockwave-0-0'),
            );
        expect(shockMid.t, greaterThan(0.2));

        // Finish flight: victim lands in yard with bump.
        await tester.pump(kCaptureFlightDuration - kCaptureFlightDuration ~/ 2);
        // The flight's ticker starts on the frame after the landing, so it
        // completes one short frame later; one more frame builds the bump.
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump();
        final Offset endVictim = tester.getCenter(
          find.byKey(const Key('token-1-2')),
        );
        final Offset linearMid = Offset.lerp(startVictim, endVictim, 0.5)!;
        expect((midVictim - linearMid).distance, greaterThan(10.0));
        expect(find.byKey(const Key('board-yard-bump-1-2')), findsOneWidget);

        // Let shockwave and bump finish cleanly.
        await tester.pump(kYardLandingBumpDuration);
        await tester.pump(kCaptureShockwaveDuration);
        expect(
          find.byKey(const Key('board-capture-shockwave-0-0')),
          findsNothing,
        );
        expect(find.byKey(const Key('board-capture-recoil-0-0')), findsNothing);
        expect(find.byKey(const Key('board-yard-bump-1-2')), findsNothing);
      },
    );

    testWidgets(
      'reduced motion: static shockwave, static recoil, straight flight and '
      'static yard bump for the same durations',
      (WidgetTester tester) async {
        final GlobalKey<_BoardHostState> hostKey = GlobalKey<_BoardHostState>();
        final Map<int, List<int>> before = <int, List<int>>{
          0: <int>[3, -1, -1, -1],
          1: <int>[-1, -1, 44, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        };
        await tester.pumpWidget(
          _boardHarness(
            hostKey: hostKey,
            tokens: before,
            mySeat: 0,
            disableAnimations: true,
          ),
        );
        await tester.pump();

        final Offset startVictim = tester.getCenter(
          find.byKey(const Key('token-1-2')),
        );

        hostKey.currentState!.setTokens(<int, List<int>>{
          0: <int>[5, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDurationReduced);
        await tester.pump(kTokenStepDurationReduced);

        expect(
          find.byKey(const Key('board-capture-shockwave-0-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('board-capture-recoil-0-0')),
          findsOneWidget,
        );
        final CaptureShockwavePainter shock =
            _painterUnder<CaptureShockwavePainter>(
              tester,
              const Key('board-capture-shockwave-0-0'),
            );
        expect(shock.reduced, isTrue);
        expect(
          _renderScaleOf(tester, find.byKey(const Key('token-0-0'))),
          closeTo(1.0, 0.001),
        );

        // Halfway through reduced flight: straight line, no arc lift.
        await tester.pump(kCaptureFlightDurationReduced ~/ 2);
        final Offset midVictim = tester.getCenter(
          find.byKey(const Key('token-1-2')),
        );
        await tester.pump(
          kCaptureFlightDurationReduced - kCaptureFlightDurationReduced ~/ 2,
        );
        // The flight's ticker starts on the frame after the landing, so it
        // completes one short frame later; one more frame builds the bump.
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump();
        final Offset endVictim = tester.getCenter(
          find.byKey(const Key('token-1-2')),
        );
        final Offset linearMid = Offset.lerp(startVictim, endVictim, 0.5)!;
        expect((midVictim - linearMid).distance, lessThanOrEqualTo(1.0));

        // Static yard bump appears with scale 1.0 and lasts kYardLandingBumpDuration.
        expect(find.byKey(const Key('board-yard-bump-1-2')), findsOneWidget);
        final YardLandingBumpPainter bumpPainter =
            _painterUnder<YardLandingBumpPainter>(
              tester,
              const Key('board-yard-bump-1-2'),
            );
        expect(bumpPainter.reduced, isTrue);
        expect(
          _renderScaleOf(tester, find.byKey(const Key('token-1-2'))),
          closeTo(1.0, 0.001),
        );

        // Shockwave still holds static until kCaptureShockwaveDuration elapses.
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('board-capture-shockwave-0-0')),
          findsOneWidget,
        );
        await tester.pump(kCaptureShockwaveDuration);
        expect(
          find.byKey(const Key('board-capture-shockwave-0-0')),
          findsNothing,
        );
        expect(find.byKey(const Key('board-yard-bump-1-2')), findsNothing);
      },
    );

    testWidgets(
      'the board plays no haptic for the captured seat, a spectator or a '
      'muted capturer (the landing cues carry the felt part)',
      (WidgetTester tester) async {
        // Captured seat (seat 1): its felt cue is capturedMe, played by the
        // screen, so the board itself stays silent.
        final List<String> victimHaptics = _captureHaptics(tester);
        final GlobalKey<_BoardHostState> victimHost =
            GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(
            hostKey: victimHost,
            mySeat: 1,
            tokens: <int, List<int>>{
              0: <int>[3, -1, -1, -1],
              1: <int>[-1, -1, 44, -1],
              2: <int>[-1, -1, -1, -1],
              3: <int>[-1, -1, -1, -1],
            },
          ),
        );
        await tester.pump();
        victimHost.currentState!.setTokens(<int, List<int>>{
          0: <int>[5, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDuration);
        await tester.pump(kTokenStepDuration);
        expect(victimHaptics, isEmpty);

        // Spectator (mySeat == null) gets no haptic.
        victimHaptics.clear();
        final GlobalKey<_BoardHostState> specHost =
            GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(
            hostKey: specHost,
            mySeat: null,
            tokens: <int, List<int>>{
              0: <int>[3, -1, -1, -1],
              1: <int>[-1, -1, 44, -1],
              2: <int>[-1, -1, -1, -1],
              3: <int>[-1, -1, -1, -1],
            },
          ),
        );
        await tester.pump();
        specHost.currentState!.setTokens(<int, List<int>>{
          0: <int>[5, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDuration);
        await tester.pump(kTokenStepDuration);
        expect(victimHaptics, isEmpty);

        // Capturer with haptics turned off gets no haptic.
        final GlobalKey<_BoardHostState> mutedHost =
            GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(
            hostKey: mutedHost,
            mySeat: 0,
            settings: FeedbackSettings.forTest(haptics: false),
            tokens: <int, List<int>>{
              0: <int>[3, -1, -1, -1],
              1: <int>[-1, -1, 44, -1],
              2: <int>[-1, -1, -1, -1],
              3: <int>[-1, -1, -1, -1],
            },
          ),
        );
        await tester.pump();
        mutedHost.currentState!.setTokens(<int, List<int>>{
          0: <int>[5, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDuration);
        await tester.pump(kTokenStepDuration);
        expect(victimHaptics, isEmpty);
      },
    );

    testWidgets(
      'coexists with capture gloat and keeps gloat sound delay unchanged',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        // Seat 1 moves from 3 to 5 (abs 18), capturing seat 0 at progress 18.
        final RollTrayDrive drive = await _mountGameScreen(
          tester,
          mySeat: 0,
          seats: <Map<String, Object?>>[
            seatJson(0, name: 'Sam', tokens: const <int>[18, -1, -1, -1]),
            seatJson(1, name: 'Bob', tokens: const <int>[3, -1, -1, -1]),
          ],
          turn: turnJson(
            seat: 1,
            phase: 'await_move',
            k: 1,
            value: 2,
            legal: const <int>[0],
          ),
        );
        try {
          await drive.push(tester, 'moved', <String, Object?>{
            'seat': 1,
            'token': 0,
            'from': 3,
            'to': 5,
            'captured': <Map<String, Object?>>[
              <String, Object?>{'seat': 0, 'token': 0},
            ],
            'extra_roll': true,
          });
          await tester.pump(kTokenStepDuration);
          await tester.pump(kTokenStepDuration);
          await tester.pump();

          expect(
            find.byKey(const Key('board-capture-shockwave-1-0')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('capture-gloat-1')), findsOneWidget);
          // The captured seat feels the capturedMe landing cue once and
          // no second, raw haptic on top of it.
          expect(haptics, isEmpty);
          expect(cueCount(drive.feedback, FeedbackCue.capturedMe), 1);
          expect(cueCount(drive.feedback, FeedbackCue.gloat), 0);

          await tester.pump(
            kCaptureGloatSoundDelay - const Duration(milliseconds: 20),
          );
          expect(cueCount(drive.feedback, FeedbackCue.gloat), 0);

          await tester.pump(const Duration(milliseconds: 30));
          expect(cueCount(drive.feedback, FeedbackCue.gloat), 1);
          expect(find.byKey(const Key('capture-gloat-1')), findsOneWidget);
        } finally {
          await releaseGame(tester, drive);
        }
      },
    );
  });

  group('B3 yard gate launch', () {
    testWidgets(
      'full motion: seat-colour burst and pop-in scale 0.6 -> overshoot -> 1.0',
      (WidgetTester tester) async {
        final GlobalKey<_BoardHostState> hostKey = GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(hostKey: hostKey, tokens: _allInYard(), mySeat: 0),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(<int, List<int>>{
          0: <int>[0, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDuration);

        expect(
          find.byKey(const Key('board-yard-launch-burst-0-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('board-yard-launch-pop-0-0')),
          findsOneWidget,
        );
        final YardLaunchBurstPainter burst =
            _painterUnder<YardLaunchBurstPainter>(
              tester,
              const Key('board-yard-launch-burst-0-0'),
            );
        expect(burst.reduced, isFalse);

        // Starts near 0.6 scale on arrival.
        final double startScale = _renderScaleOf(
          tester,
          find.byKey(const Key('token-0-0')),
        );
        expect(startScale, closeTo(0.6, 0.05));

        // Overshoots above 1.0 around 65% through the pop.
        await tester.pump(const Duration(milliseconds: 220));
        final double peakScale = _renderScaleOf(
          tester,
          find.byKey(const Key('token-0-0')),
        );
        expect(peakScale, greaterThan(1.03));

        // Clears cleanly after kYardLaunchDuration and returns to scale 1.0.
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('board-yard-launch-burst-0-0')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('board-yard-launch-pop-0-0')),
          findsNothing,
        );
        expect(
          _renderScaleOf(tester, find.byKey(const Key('token-0-0'))),
          closeTo(1.0, 0.001),
        );
      },
    );

    testWidgets(
      'reduced motion: static launch burst for same duration with scale 1.0',
      (WidgetTester tester) async {
        final GlobalKey<_BoardHostState> hostKey = GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(
            hostKey: hostKey,
            tokens: _allInYard(),
            mySeat: 0,
            disableAnimations: true,
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(<int, List<int>>{
          0: <int>[0, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDurationReduced);

        expect(
          find.byKey(const Key('board-yard-launch-burst-0-0')),
          findsOneWidget,
        );
        final YardLaunchBurstPainter burst =
            _painterUnder<YardLaunchBurstPainter>(
              tester,
              const Key('board-yard-launch-burst-0-0'),
            );
        expect(burst.reduced, isTrue);
        expect(
          _renderScaleOf(tester, find.byKey(const Key('token-0-0'))),
          closeTo(1.0, 0.001),
        );

        // Still showing just before kYardLaunchDuration ends, gone after.
        await tester.pump(
          kYardLaunchDuration - const Duration(milliseconds: 40),
        );
        expect(
          find.byKey(const Key('board-yard-launch-burst-0-0')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.byKey(const Key('board-yard-launch-burst-0-0')),
          findsNothing,
        );
      },
    );
  });

  group('B4 home crown snap', () {
    testWidgets(
      'full motion: crown snap, short glow and home count tick appear and clear',
      (WidgetTester tester) async {
        final GlobalKey<_BoardHostState> hostKey = GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(
            hostKey: hostKey,
            mySeat: 0,
            tokens: <int, List<int>>{
              0: <int>[55, -1, -1, -1],
              1: <int>[-1, -1, -1, -1],
              2: <int>[-1, -1, -1, -1],
              3: <int>[-1, -1, -1, -1],
            },
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(<int, List<int>>{
          0: <int>[57, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDuration);
        await tester.pump(kTokenStepDuration);

        expect(find.byKey(const Key('board-home-burst-0-0')), findsOneWidget);
        expect(find.byKey(const Key('board-home-crown-0-0')), findsOneWidget);
        expect(
          find.byKey(const Key('board-home-count-tick-0')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('board-finished-count-0')), findsOneWidget);

        final HomeCrownSnapPainter crown = _painterUnder<HomeCrownSnapPainter>(
          tester,
          const Key('board-home-crown-0-0'),
        );
        final HomeCountTickPainter tick = _painterUnder<HomeCountTickPainter>(
          tester,
          const Key('board-home-count-tick-0'),
        );
        expect(crown.reduced, isFalse);
        expect(tick.reduced, isFalse);

        await tester.pump(
          kHomeCountTickDuration + const Duration(milliseconds: 20),
        );
        expect(find.byKey(const Key('board-home-count-tick-0')), findsNothing);
        expect(find.byKey(const Key('board-home-crown-0-0')), findsOneWidget);

        await tester.pump(kHomeCrownDuration);
        expect(find.byKey(const Key('board-home-crown-0-0')), findsNothing);
      },
    );

    testWidgets(
      'reduced motion: static crown and count tick hold for the same durations',
      (WidgetTester tester) async {
        final GlobalKey<_BoardHostState> hostKey = GlobalKey<_BoardHostState>();
        await tester.pumpWidget(
          _boardHarness(
            hostKey: hostKey,
            mySeat: 0,
            disableAnimations: true,
            tokens: <int, List<int>>{
              0: <int>[55, -1, -1, -1],
              1: <int>[-1, -1, -1, -1],
              2: <int>[-1, -1, -1, -1],
              3: <int>[-1, -1, -1, -1],
            },
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(<int, List<int>>{
          0: <int>[57, -1, -1, -1],
          1: <int>[-1, -1, -1, -1],
          2: <int>[-1, -1, -1, -1],
          3: <int>[-1, -1, -1, -1],
        });
        await tester.pump();
        await tester.pump(kTokenStepDurationReduced);
        await tester.pump(kTokenStepDurationReduced);

        expect(find.byKey(const Key('board-home-crown-0-0')), findsOneWidget);
        expect(
          find.byKey(const Key('board-home-count-tick-0')),
          findsOneWidget,
        );

        final HomeCrownSnapPainter crown = _painterUnder<HomeCrownSnapPainter>(
          tester,
          const Key('board-home-crown-0-0'),
        );
        final HomeCountTickPainter tick = _painterUnder<HomeCountTickPainter>(
          tester,
          const Key('board-home-count-tick-0'),
        );
        expect(crown.reduced, isTrue);
        expect(tick.reduced, isTrue);

        await tester.pump(
          kHomeCrownDuration - const Duration(milliseconds: 50),
        );
        expect(find.byKey(const Key('board-home-crown-0-0')), findsOneWidget);
        expect(find.byKey(const Key('board-home-count-tick-0')), findsNothing);

        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byKey(const Key('board-home-crown-0-0')), findsNothing);
      },
    );
  });

  group('B5 six flare', () {
    testWidgets(
      'full motion: star flare behind own die and light haptic on six, '
      'absent on non-six and other seats',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        final RollTrayDrive drive = await _mountGameScreen(
          tester,
          mySeat: 0,
          seats: twoSeats(mine: const <int>[10, 20, -1, -1]),
        );
        try {
          // Own 6 triggers star flare and light impact.
          await drive.push(tester, 'rolled', <String, Object?>{
            'seat': 0,
            'value': 6,
            'legal': const <int>[],
            'deadline_ms': rollTrayDeadlineMs,
            'k': 1,
            'reveal': rollTrayReveal,
            'queue': const <int>[6],
          });
          await drive.push(tester, 'turn', <String, Object?>{
            'seat': 0,
            'phase': 'await_roll',
            'deadline_ms': rollTrayDeadlineMs,
            'queue': const <int>[6],
          });

          expect(find.byKey(const Key('game-die-six-flare')), findsOneWidget);
          expect(find.byKey(bigFaceKey(6)), findsOneWidget);
          expect(haptics, <String>['HapticFeedbackType.lightImpact']);

          final SixStarFlarePainter flare = _painterUnder<SixStarFlarePainter>(
            tester,
            const Key('game-die-six-flare'),
          );
          expect(flare.reduced, isFalse);

          // Flare clears after kSixFlareDuration.
          await tester.pump(
            kSixFlareDuration + const Duration(milliseconds: 20),
          );
          expect(find.byKey(const Key('game-die-six-flare')), findsNothing);

          // Own 4 triggers neither flare nor light haptic.
          haptics.clear();
          await drive.push(tester, 'rolled', <String, Object?>{
            'seat': 0,
            'value': 4,
            'legal': const <int>[0, 1],
            'deadline_ms': rollTrayDeadlineMs,
            'k': 2,
            'reveal': rollTrayReveal,
            'queue': const <int>[6, 4],
          });
          expect(find.byKey(const Key('game-die-six-flare')), findsNothing);
          expect(haptics, isEmpty);

          // Another seat rolling a 6 triggers neither flare nor light haptic.
          await drive.push(tester, 'rolled', <String, Object?>{
            'seat': 1,
            'value': 6,
            'legal': const <int>[0],
            'deadline_ms': rollTrayDeadlineMs,
            'k': 3,
            'reveal': rollTrayReveal,
            'queue': const <int>[6],
          });
          expect(find.byKey(const Key('game-die-six-flare')), findsNothing);
          expect(haptics, isEmpty);
        } finally {
          await releaseGame(tester, drive);
        }
      },
    );

    testWidgets(
      'reduced motion and Arabic RTL: static star flare shows for the same '
      'duration on own six',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        final RollTrayDrive drive = await _mountGameScreen(
          tester,
          mySeat: 0,
          disableAnimations: true,
          locale: const Locale('ar'),
          seats: twoSeats(mine: const <int>[10, 20, -1, -1]),
        );
        try {
          await drive.push(tester, 'rolled', <String, Object?>{
            'seat': 0,
            'value': 6,
            'legal': const <int>[],
            'deadline_ms': rollTrayDeadlineMs,
            'k': 1,
            'reveal': rollTrayReveal,
            'queue': const <int>[6],
          });
          await drive.push(tester, 'turn', <String, Object?>{
            'seat': 0,
            'phase': 'await_roll',
            'deadline_ms': rollTrayDeadlineMs,
            'queue': const <int>[6],
          });

          expect(find.byKey(const Key('game-die-six-flare')), findsOneWidget);
          final SixStarFlarePainter flare = _painterUnder<SixStarFlarePainter>(
            tester,
            const Key('game-die-six-flare'),
          );
          expect(flare.reduced, isTrue);
          expect(haptics, <String>['HapticFeedbackType.lightImpact']);

          // Still present just before kSixFlareDuration, gone right after.
          await tester.pump(
            kSixFlareDuration - const Duration(milliseconds: 40),
          );
          expect(find.byKey(const Key('game-die-six-flare')), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 60));
          expect(find.byKey(const Key('game-die-six-flare')), findsNothing);
        } finally {
          await releaseGame(tester, drive);
        }
      },
    );

    testWidgets('spectator sees no six flare and gets no light haptic', (
      WidgetTester tester,
    ) async {
      final List<String> haptics = _captureHaptics(tester);
      final RollTrayDrive drive = await _mountGameScreen(
        tester,
        sendSeatAssigned: false,
        seats: twoSeats(mine: const <int>[10, 20, -1, -1]),
      );
      try {
        await drive.push(tester, 'rolled', <String, Object?>{
          'seat': 0,
          'value': 6,
          'legal': const <int>[0],
          'deadline_ms': rollTrayDeadlineMs,
          'k': 1,
          'reveal': rollTrayReveal,
          'queue': const <int>[6],
        });
        expect(find.byKey(const Key('game-die-six-flare')), findsNothing);
        expect(haptics, isEmpty);
      } finally {
        await releaseGame(tester, drive);
      }
    });
  });

  group('B13 timer urgency', () {
    testWidgets(
      'full motion: my own last 10s pulse once per second and last 3s give '
      'one selection-click haptic each',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        final RollTrayDrive drive = await _mountGameScreen(
          tester,
          mySeat: 0,
          turn: _timerTurn(seat: 0, deadlineMs: 11000, segmentMs: 45000),
        );
        try {
          // At 11 s: no urgency mark and no haptic.
          expect(
            find.byKey(const Key('game-header-timer-urgency')),
            findsNothing,
          );
          expect(haptics, isEmpty);

          // Tick to 10 s: urgency pulse appears, still no haptic above 3 s.
          await tester.pump(const Duration(seconds: 1));
          expect(
            find.byKey(const Key('game-header-timer-urgency')),
            findsOneWidget,
          );
          final TimerUrgencyPulsePainter p10 =
              _painterUnder<TimerUrgencyPulsePainter>(
                tester,
                const Key('game-header-timer-urgency'),
              );
          expect(p10.reduced, isFalse);
          expect(haptics, isEmpty);

          // Advance through 9..4 s: still no selection clicks.
          for (int i = 0; i < 6; i++) {
            await tester.pump(const Duration(seconds: 1));
          }
          expect(haptics, isEmpty);

          // 3 s -> first selection click.
          await tester.pump(const Duration(seconds: 1));
          expect(haptics, <String>['HapticFeedbackType.selectionClick']);

          // 2 s -> second selection click.
          await tester.pump(const Duration(seconds: 1));
          expect(haptics, <String>[
            'HapticFeedbackType.selectionClick',
            'HapticFeedbackType.selectionClick',
          ]);

          // 1 s -> third selection click.
          await tester.pump(const Duration(seconds: 1));
          expect(haptics, <String>[
            'HapticFeedbackType.selectionClick',
            'HapticFeedbackType.selectionClick',
            'HapticFeedbackType.selectionClick',
          ]);

          // 0 s (time up) -> urgency mark gone and no 4th click.
          await tester.pump(const Duration(seconds: 1));
          expect(
            find.byKey(const Key('game-header-timer-urgency')),
            findsNothing,
          );
          expect(haptics, hasLength(3));
        } finally {
          await releaseGame(tester, drive);
        }
      },
    );

    testWidgets(
      'reduced motion and Arabic RTL: static urgency mark with no movement '
      'and last 3s selection-click haptics',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        final RollTrayDrive drive = await _mountGameScreen(
          tester,
          mySeat: 0,
          disableAnimations: true,
          locale: const Locale('ar'),
          turn: _timerTurn(seat: 0, deadlineMs: 4000, segmentMs: 45000),
        );
        try {
          expect(
            find.byKey(const Key('game-header-timer-urgency')),
            findsOneWidget,
          );
          final TimerUrgencyPulsePainter painter =
              _painterUnder<TimerUrgencyPulsePainter>(
                tester,
                const Key('game-header-timer-urgency'),
              );
          expect(painter.reduced, isTrue);
          expect(painter.progress, 0.0);
          expect(haptics, isEmpty);

          // Tick through 3, 2, 1 s: static mark stays and clicks fire 3 times.
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(milliseconds: 100));
          final TimerUrgencyPulsePainter afterTick =
              _painterUnder<TimerUrgencyPulsePainter>(
                tester,
                const Key('game-header-timer-urgency'),
              );
          expect(afterTick.reduced, isTrue);
          expect(afterTick.progress, 0.0);
          expect(haptics, <String>['HapticFeedbackType.selectionClick']);

          await tester.pump(const Duration(milliseconds: 900));
          await tester.pump(const Duration(seconds: 1));
          expect(haptics, hasLength(3));
        } finally {
          await releaseGame(tester, drive);
        }
      },
    );

    testWidgets(
      'never activates urgency mark or selection-click haptics for another '
      'seat or when haptics are off',
      (WidgetTester tester) async {
        final List<String> haptics = _captureHaptics(tester);
        final RollTrayDrive otherDrive = await _mountGameScreen(
          tester,
          mySeat: 0,
          turn: _timerTurn(seat: 1, deadlineMs: 4000, segmentMs: 45000),
        );
        try {
          for (int i = 0; i < 4; i++) {
            await tester.pump(const Duration(seconds: 1));
            expect(
              find.byKey(const Key('game-header-timer-urgency')),
              findsNothing,
            );
          }
          expect(haptics, isEmpty);
        } finally {
          await releaseGame(tester, otherDrive);
        }

        // My turn with haptics turned off: mark shows, zero haptics fire.
        final RollTrayDrive mutedDrive = await _mountGameScreen(
          tester,
          mySeat: 0,
          settings: FeedbackSettings.forTest(haptics: false),
          turn: _timerTurn(seat: 0, deadlineMs: 4000, segmentMs: 45000),
        );
        try {
          expect(
            find.byKey(const Key('game-header-timer-urgency')),
            findsOneWidget,
          );
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          expect(haptics, isEmpty);
        } finally {
          await releaseGame(tester, mutedDrive);
        }
      },
    );
  });
}
