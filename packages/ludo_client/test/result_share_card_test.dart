// Widget tests for A1: sharing a PNG result card from the end card via
// RepaintBoundary. Covers ResultShareCard contents in English and Arabic,
// verified-fair badge gating, PNG capture bytes, reduced motion, and legacy
// shareText compatibility.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/end_card.dart';
import 'package:ludo_client/src/game_stats.dart';
import 'package:ludo_client/src/result_share_card.dart';
import 'package:ludo_client/src/seat_mark.dart';
import 'package:ludo_client/src/theme.dart' show LudoColors, buildAppTheme;

const String _verifyUrl = 'https://provefair.app/v/abcdef1234567890';

Widget _harness(
  Widget child, {
  Locale locale = const Locale('en'),
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    locale: locale,
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: (BuildContext context, Widget? child) {
      final MediaQueryData data = MediaQuery.of(context);
      return MediaQuery(
        data: data.copyWith(disableAnimations: disableAnimations),
        child: child!,
      );
    },
    home: child,
  );
}

void main() {
  group('ResultShareCard layout and content', () {
    for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
      testWidgets(
        '${locale.languageCode}: displays app name, winner, seats with shapes, '
        'and verify link as text without overflow',
        (WidgetTester tester) async {
          await tester.binding.setSurfaceSize(const Size(390, 844));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            _harness(
              const Scaffold(
                body: Center(
                  child: ResultShareCard(
                    verifyUrl: _verifyUrl,
                    winnerSeat: 0,
                    winnerName: 'Sam',
                    fairVerified: true,
                    seats: <ResultShareSeat>[
                      ResultShareSeat(
                        seat: 0,
                        name: 'Sam',
                        place: 1,
                        isWinner: true,
                      ),
                      ResultShareSeat(seat: 1, name: 'Karim', place: 2),
                    ],
                  ),
                ),
              ),
              locale: locale,
              disableAnimations: true,
            ),
          );
          await tester.pump();

          final AppLocalizations loc = AppLocalizations.of(
            tester.element(find.byType(ResultShareCard)),
          );
          expect(
            find.byKey(const Key('result-share-card-app-name')),
            findsOneWidget,
          );
          expect(find.text(loc.appTitle), findsOneWidget);
          expect(
            find.byKey(const Key('result-share-card-fair-badge')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('result-share-card-winner')),
            findsOneWidget,
          );
          expect(find.text(loc.gameOverPlayerWins('Sam')), findsOneWidget);
          expect(
            find.byKey(const Key('result-share-card-seat-0')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('result-share-card-seat-1')),
            findsOneWidget,
          );
          // Every seat carries a SeatMark shape alongside its colour.
          expect(
            find.descendant(
              of: find.byKey(const Key('result-share-card-seats')),
              matching: find.byType(SeatMark),
            ),
            findsNWidgets(2),
          );
          expect(
            tester
                .widget<Text>(
                  find.byKey(const Key('result-share-card-verify-url')),
                )
                .data,
            _verifyUrl,
          );
        },
      );
    }

    testWidgets('hides verified badge when fairVerified is false', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const Scaffold(
            body: Center(
              child: ResultShareCard(
                verifyUrl: _verifyUrl,
                winnerSeat: 0,
                winnerName: 'Sam',
                fairVerified: false,
                seats: <ResultShareSeat>[
                  ResultShareSeat(seat: 0, name: 'Sam', isWinner: true),
                ],
              ),
            ),
          ),
          disableAnimations: true,
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const Key('result-share-card-fair-badge')),
        findsNothing,
      );
    });
  });

  group('EndCard share button PNG capture', () {
    for (final bool reducedMotion in const <bool>[false, true]) {
      testWidgets(
        'tapping end-card-share-button captures a real PNG and shares text '
        '(disableAnimations=$reducedMotion)',
        (WidgetTester tester) async {
          final SemanticsHandle semantics = tester.ensureSemantics();
          await tester.binding.setSurfaceSize(const Size(390, 844));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final Completer<(String, List<int>?)> captured =
              Completer<(String, List<int>?)>();

          await tester.pumpWidget(
            _harness(
              Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: EndCard(
                    mySeat: 0,
                    winnerSeat: 0,
                    winnerName: 'Sam',
                    seatColors: LudoColors.seats,
                    occupiedSeats: const <int>[0, 1],
                    seatNames: const <int, String>{0: 'Sam', 1: 'Karim'},
                    stats: const GameStats(
                      rolls: 12,
                      sixes: 2,
                      capturesMade: 1,
                      timesCaptured: 0,
                      tokensHome: 4,
                      complete: true,
                    ),
                    verifyUrl: _verifyUrl,
                    onVerify: () {},
                    onNewTable: () {},
                    shareResult: (String text, List<int>? pngBytes) async {
                      if (!captured.isCompleted) {
                        captured.complete((text, pngBytes));
                      }
                    },
                  ),
                ),
              ),
              disableAnimations: reducedMotion,
            ),
          );
          await tester.pump();
          if (!reducedMotion) {
            await tester.pump(const Duration(milliseconds: 1300));
          }

          final Finder shareButton = find.byKey(
            const Key('end-card-share-button'),
          );
          expect(shareButton, findsOneWidget);
          final Size size = tester.getSize(shareButton);
          expect(size.width, greaterThanOrEqualTo(48.0));
          expect(size.height, greaterThanOrEqualTo(48.0));

          final AppLocalizations loc = AppLocalizations.of(
            tester.element(find.byType(EndCard)),
          );
          expect(tester.getSemantics(shareButton).label, loc.endShareButton);

          await tester.tap(shareButton);
          // The capture waits for a frame, then encodes on the real event
          // loop: alternate frames and real time until the share lands.
          for (int i = 0; i < 50 && !captured.isCompleted; i++) {
            await tester.pump();
            await tester.runAsync<void>(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
          }
          expect(captured.isCompleted, isTrue);
          final (String text, List<int>? pngBytes) = await captured.future;
          await tester.pump();

          expect(text, loc.endShareWin(_verifyUrl));
          expect(pngBytes, isNotNull);
          expect(pngBytes!.length, greaterThan(8));
          // PNG magic signature: 89 50 4E 47 0D 0A 1A 0A.
          expect(pngBytes.sublist(0, 8), <int>[
            0x89,
            0x50,
            0x4E,
            0x47,
            0x0D,
            0x0A,
            0x1A,
            0x0A,
          ]);
          semantics.dispose();
        },
      );
    }
  });
}
