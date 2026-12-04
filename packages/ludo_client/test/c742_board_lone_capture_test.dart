// Tests for work/ludo/orders/742-local-walk-on-tap.md, "The board change this
// needs" and L4/L9: a `tokens` diff whose only change is ONE token of a seat
// going from progress p >= 0 to -1 plays as that token's capture flight, held
// on its old square until the move currently playing (if any) and every move
// queued before it have landed, then flying home over kCaptureFlightDuration.
// Every other diff shape keeps today's handling.
//
// Written from the order's text. Mounting follows test/token_travel_test.dart:
// a bare LudoBoard under a MaterialApp, rebuilt through a small host widget
// the way a screen hands the board a fresh snapshot. No pumpAndSettle: every
// wait is a pump with an explicit duration on the test clock, or a bounded
// loop that stops on a condition.
//
// Seat 1 token 2 at progress 46 sits on the same absolute square that seat 0
// reaches at progress 7 (the pairing test/token_travel_test.dart uses).

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/board.dart';

const List<int> _seats = <int>[0, 1, 2, 3];
const double _boardSide = 400;
const double _cellSize = _boardSide / 15;

Map<int, List<int>> _tokens({
  List<int> s0 = const <int>[-1, -1, -1, -1],
  List<int> s1 = const <int>[-1, -1, -1, -1],
  List<int> s2 = const <int>[-1, -1, -1, -1],
  List<int> s3 = const <int>[-1, -1, -1, -1],
}) => <int, List<int>>{0: s0, 1: s1, 2: s2, 3: s3};

/// Where the board draws token [tokenIndex] of [seat] when it rests at
/// [progress], in board coordinates (same arithmetic as the C-252 tests).
Offset _expectedCenter({
  required int seat,
  required int tokenIndex,
  required int progress,
}) {
  final BoardCell cell = toView(
    cellFor(seat: seat, progress: progress, tokenIndex: tokenIndex),
    viewQuarters(null),
  );
  final double fan = progress == -1 ? 0 : _cellSize * 0.12;
  final double fanDx = tokenIndex.isEven ? -fan : fan;
  final double fanDy = tokenIndex < 2 ? -fan : fan;
  return Offset(
    cell.col * _cellSize + _cellSize / 2 + fanDx,
    cell.row * _cellSize + _cellSize / 2 + fanDy,
  );
}

Offset _drawn(WidgetTester tester, int seat, int tokenIndex) =>
    tester.getCenter(find.byKey(Key('token-$seat-$tokenIndex'))) -
    tester.getTopLeft(find.byType(LudoBoard));

double _distanceTo(
  WidgetTester tester, {
  required int seat,
  required int tokenIndex,
  required int progress,
}) =>
    (_drawn(tester, seat, tokenIndex) -
            _expectedCenter(
              seat: seat,
              tokenIndex: tokenIndex,
              progress: progress,
            ))
        .distance;

void _expectAt(
  WidgetTester tester, {
  required int seat,
  required int tokenIndex,
  required int progress,
  required String because,
  double tolerance = 0.5,
}) {
  final double distance = _distanceTo(
    tester,
    seat: seat,
    tokenIndex: tokenIndex,
    progress: progress,
  );
  expect(
    distance <= tolerance,
    isTrue,
    reason:
        '$because: token-$seat-$tokenIndex should be drawn on the square of '
        'progress $progress (${_expectedCenter(seat: seat, tokenIndex: tokenIndex, progress: progress)}), '
        'actual ${_drawn(tester, seat, tokenIndex)}, distance '
        '${distance.toStringAsFixed(2)}px (scenario: seat=$seat '
        'token=$tokenIndex progress=$progress)',
  );
}

/// The token is on the open road between its old square and the yard: more
/// than a pixel from both ends.
void _expectInFlight(
  WidgetTester tester, {
  required int seat,
  required int tokenIndex,
  required int fromProgress,
  required String because,
}) {
  final double fromDistance = _distanceTo(
    tester,
    seat: seat,
    tokenIndex: tokenIndex,
    progress: fromProgress,
  );
  final double yardDistance = _distanceTo(
    tester,
    seat: seat,
    tokenIndex: tokenIndex,
    progress: -1,
  );
  expect(
    fromDistance > 1 && yardDistance > 1,
    isTrue,
    reason:
        '$because: token-$seat-$tokenIndex should be mid capture flight '
        '(more than 1px from its old square of progress $fromProgress and '
        'from the yard), but it is ${fromDistance.toStringAsFixed(2)}px from '
        'the old square and ${yardDistance.toStringAsFixed(2)}px from the '
        'yard (scenario: seat=$seat token=$tokenIndex from=$fromProgress)',
  );
}

class _Host extends StatefulWidget {
  const _Host({
    super.key,
    required this.tokens,
    this.onTokenStep,
    this.onMoveLanded,
  });

  final Map<int, List<int>> tokens;
  final void Function(int seat, int token)? onTokenStep;
  final void Function(int seat, int token)? onMoveLanded;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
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
      mySeat: null,
      legal: const <int>{},
      onTokenStep: widget.onTokenStep,
      onMoveLanded: widget.onMoveLanded,
    );
  }
}

Widget _harness({
  required GlobalKey<_HostState> hostKey,
  required Map<int, List<int>> tokens,
  void Function(int seat, int token)? onTokenStep,
  void Function(int seat, int token)? onMoveLanded,
  bool disableAnimations = false,
}) {
  final Widget host = _Host(
    key: hostKey,
    tokens: tokens,
    onTokenStep: onTokenStep,
    onMoveLanded: onMoveLanded,
  );
  return MaterialApp(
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
          child: disableAnimations
              ? Builder(
                  builder: (BuildContext context) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(disableAnimations: true),
                    child: host,
                  ),
                )
              : host,
        ),
      ),
    ),
  );
}

void main() {
  group('lone capture: nothing is playing', () {
    testWidgets(
      'B1 a diff whose only change is one victim 46 -> -1 plays as a capture '
      'flight: still on its old square one frame after the rebuild, between '
      'square and yard half way, in the yard after kCaptureFlightDuration, and '
      'no step is ever reported',
      (WidgetTester tester) async {
        final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
        final List<(int, int)> steps = <(int, int)>[];
        await tester.pumpWidget(
          _harness(
            hostKey: hostKey,
            tokens: _tokens(
              s0: const <int>[7, -1, -1, -1],
              s1: const <int>[-1, -1, 46, -1],
            ),
            onTokenStep: (int s, int t) => steps.add((s, t)),
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, -1, -1, -1],
            s1: const <int>[-1, -1, -1, -1],
          ),
        );
        await tester.pump();
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: 46,
          because:
              'one frame after the rebuild a lone victim has not left its '
              'square (today the board snaps it home)',
        );

        await tester.pump(kCaptureFlightDuration ~/ 2);
        _expectInFlight(
          tester,
          seat: 1,
          tokenIndex: 2,
          fromProgress: 46,
          because: 'half of kCaptureFlightDuration after the rebuild',
        );

        await tester.pump(kCaptureFlightDuration);
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: -1,
          because: 'kCaptureFlightDuration after the flight began',
        );
        _expectAt(
          tester,
          seat: 0,
          tokenIndex: 0,
          progress: 7,
          because: 'the mover, which never changed, stays put',
        );
        expect(
          steps,
          isEmpty,
          reason:
              'a lone capture moves no mover, so onTokenStep must not fire; '
              'got $steps (scenario: victim seat 1 token 2 from 46)',
        );
      },
    );

    testWidgets('B1r the same lone capture under reduced motion flies for '
        'kCaptureFlightDurationReduced', (WidgetTester tester) async {
      final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
      await tester.pumpWidget(
        _harness(
          hostKey: hostKey,
          disableAnimations: true,
          tokens: _tokens(
            s0: const <int>[7, -1, -1, -1],
            s1: const <int>[-1, -1, 46, -1],
          ),
        ),
      );
      await tester.pump();

      hostKey.currentState!.setTokens(
        _tokens(
          s0: const <int>[7, -1, -1, -1],
          s1: const <int>[-1, -1, -1, -1],
        ),
      );
      await tester.pump();
      _expectAt(
        tester,
        seat: 1,
        tokenIndex: 2,
        progress: 46,
        because: 'reduced motion, one frame after the rebuild',
      );
      await tester.pump(kCaptureFlightDurationReduced ~/ 2);
      _expectInFlight(
        tester,
        seat: 1,
        tokenIndex: 2,
        fromProgress: 46,
        because: 'reduced motion, half of kCaptureFlightDurationReduced',
      );
      await tester.pump(kCaptureFlightDurationReduced);
      _expectAt(
        tester,
        seat: 1,
        tokenIndex: 2,
        progress: -1,
        because: 'reduced motion, after kCaptureFlightDurationReduced',
      );
    });
  });

  group('lone capture: held behind the walk that is playing', () {
    testWidgets(
      'B2 the mover is already drawn on its way to 7 (3 -> 7 given first); '
      'the victim 46 -> -1 arrives after one step: the mover finishes square '
      'by square without a jump, the victim stays on its square until it '
      'lands, then flies; exactly 4 steps are reported in all',
      (WidgetTester tester) async {
        final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
        final List<(int, int)> steps = <(int, int)>[];
        await tester.pumpWidget(
          _harness(
            hostKey: hostKey,
            tokens: _tokens(
              s0: const <int>[3, -1, -1, -1],
              s1: const <int>[-1, -1, 46, -1],
            ),
            onTokenStep: (int s, int t) => steps.add((s, t)),
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, -1, -1, -1],
            s1: const <int>[-1, -1, 46, -1],
          ),
        );
        await tester.pump();
        await tester.pump(kTokenStepDuration);
        _expectAt(
          tester,
          seat: 0,
          tokenIndex: 0,
          progress: 4,
          because: 'after the first step of the walk that was already playing',
        );

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, -1, -1, -1],
            s1: const <int>[-1, -1, -1, -1],
          ),
        );
        await tester.pump();
        _expectAt(
          tester,
          seat: 0,
          tokenIndex: 0,
          progress: 4,
          because:
              'one frame after the lone capture joins: the mover must not '
              'jump to its end (today the diff has no mover and snaps)',
        );
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: 46,
          because:
              'one frame after the lone capture joins: the victim waits on '
              'its square while the mover walks',
        );

        for (final int progress in <int>[5, 6, 7]) {
          await tester.pump(kTokenStepDuration);
          _expectAt(
            tester,
            seat: 0,
            tokenIndex: 0,
            progress: progress,
            because: 'the mover keeps walking one square per step',
          );
          if (progress < 7) {
            _expectAt(
              tester,
              seat: 1,
              tokenIndex: 2,
              progress: 46,
              because:
                  'the victim stays on its square until the mover has '
                  'landed (mover at $progress of 7)',
            );
          }
        }

        await tester.pump(kCaptureFlightDuration ~/ 2);
        _expectInFlight(
          tester,
          seat: 1,
          tokenIndex: 2,
          fromProgress: 46,
          because: 'half a flight after the mover landed',
        );
        await tester.pump(kCaptureFlightDuration);
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: -1,
          because: 'a full flight after the mover landed',
        );
        expect(
          steps,
          <(int, int)>[(0, 0), (0, 0), (0, 0), (0, 0)],
          reason:
              'exactly one onTokenStep per square from 3 to 7, none for the '
              'victim, never a second walk; got $steps',
        );
      },
    );

    testWidgets(
      'B3 two moves are queued ahead of the capture (token 0 walking 3 -> 7, '
      'token 1 queued 10 -> 12): the victim stays on its square until BOTH '
      'have landed, then flies',
      (WidgetTester tester) async {
        final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
        await tester.pumpWidget(
          _harness(
            hostKey: hostKey,
            tokens: _tokens(
              s0: const <int>[3, 10, -1, -1],
              s1: const <int>[-1, -1, 46, -1],
            ),
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, 10, -1, -1],
            s1: const <int>[-1, -1, 46, -1],
          ),
        );
        await tester.pump();
        await tester.pump(kTokenStepDuration);

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, 12, -1, -1],
            s1: const <int>[-1, -1, 46, -1],
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, 12, -1, -1],
            s1: const <int>[-1, -1, -1, -1],
          ),
        );
        await tester.pump();
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: 46,
          because:
              'right after the capture joins the queue, with two moves '
              'ahead of it',
        );

        // Walk the clock in 10 ms slices until the queued token has landed.
        // Until then the victim must be on its square.
        var guard = 0;
        while (_distanceTo(tester, seat: 0, tokenIndex: 1, progress: 12) >
            0.5) {
          _expectAt(
            tester,
            seat: 1,
            tokenIndex: 2,
            progress: 46,
            because:
                'the queued token 1 has not landed on 12 yet, the victim '
                'must still be on its square',
            // Token 0 has landed on the victim's square (7 for seat 0 is 46
            // for seat 1), so the board fans the two: under half a square
            // (26.7 px) off the centre, never on a neighbouring square.
            tolerance: 13,
          );
          guard += 1;
          expect(
            guard < 200,
            isTrue,
            reason:
                'token 1 never reached progress 12 within 2 s of test time '
                '(scenario: seat 0 tokens 3,10 -> 7,12)',
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        _expectAt(
          tester,
          seat: 0,
          tokenIndex: 0,
          progress: 7,
          because: 'token 0 landed before token 1',
        );

        await tester.pump(kCaptureFlightDuration ~/ 2);
        _expectInFlight(
          tester,
          seat: 1,
          tokenIndex: 2,
          fromProgress: 46,
          because: 'half a flight after both moves landed',
        );
        await tester.pump(kCaptureFlightDuration);
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: -1,
          because: 'a full flight after both moves landed',
        );
      },
    );
  });

  group('every other diff shape keeps today\'s handling', () {
    testWidgets(
      'B4a two victims going home in one diff (no mover) snap: both are in '
      'the yard one frame after the rebuild',
      (WidgetTester tester) async {
        final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
        await tester.pumpWidget(
          _harness(
            hostKey: hostKey,
            tokens: _tokens(s1: const <int>[-1, 30, 46, -1]),
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(_tokens());
        await tester.pump();
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 1,
          progress: -1,
          because: 'two victims in one diff is not a lone capture',
        );
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: -1,
          because: 'two victims in one diff is not a lone capture',
        );
      },
    );

    testWidgets('B4b a token moving backward (20 -> 10) snaps at once', (
      WidgetTester tester,
    ) async {
      final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
      await tester.pumpWidget(
        _harness(
          hostKey: hostKey,
          tokens: _tokens(s0: const <int>[20, -1, -1, -1]),
        ),
      );
      await tester.pump();

      hostKey.currentState!.setTokens(_tokens(s0: const <int>[10, -1, -1, -1]));
      await tester.pump();
      _expectAt(
        tester,
        seat: 0,
        tokenIndex: 0,
        progress: 10,
        because: 'a backward step is never walked',
      );
    });

    testWidgets(
      'B4c a whole move with its capture in one diff (mover 3 -> 7, victim '
      '46 -> -1) still plays as a move: the victim stays until the mover '
      'lands, then flies',
      (WidgetTester tester) async {
        final GlobalKey<_HostState> hostKey = GlobalKey<_HostState>();
        await tester.pumpWidget(
          _harness(
            hostKey: hostKey,
            tokens: _tokens(
              s0: const <int>[3, -1, -1, -1],
              s1: const <int>[-1, -1, 46, -1],
            ),
          ),
        );
        await tester.pump();

        hostKey.currentState!.setTokens(
          _tokens(
            s0: const <int>[7, -1, -1, -1],
            s1: const <int>[-1, -1, -1, -1],
          ),
        );
        await tester.pump();
        for (int i = 0; i < 3; i++) {
          await tester.pump(kTokenStepDuration);
          _expectAt(
            tester,
            seat: 1,
            tokenIndex: 2,
            progress: 46,
            because: 'the victim waits while the mover walks (step ${i + 1})',
          );
        }
        await tester.pump(kTokenStepDuration);
        _expectAt(
          tester,
          seat: 0,
          tokenIndex: 0,
          progress: 7,
          because: 'the mover has landed after four steps',
        );
        await tester.pump(kCaptureFlightDuration ~/ 2);
        _expectInFlight(
          tester,
          seat: 1,
          tokenIndex: 2,
          fromProgress: 46,
          because: 'half a flight after the mover landed',
        );
        await tester.pump(kCaptureFlightDuration);
        _expectAt(
          tester,
          seat: 1,
          tokenIndex: 2,
          progress: -1,
          because: 'a full flight after the mover landed',
        );
      },
    );
  });
}
