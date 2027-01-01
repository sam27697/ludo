// Order 803 ruling 2 (X332): the board name chip never overflows. The chip
// keeps its size and every mark, the name gives way first, and at normal
// board sizes nothing moves by a pixel.
//
// Two rigs: the real game screen on a 360x640 phone at text scale 2.0 with a
// tall bottom inset (where X332 was seen), and LudoBoard alone at a range of
// board sides. Real fonts in both.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/board.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;

import 'support/end_card_chat_harness.dart' show loadAppFonts;
import 'support/roll_tray_harness.dart';

const Size kPhone = Size(360, 640);
const List<String> kLangs = <String>['en', 'ar'];
const Map<String, String> kName = <String, String>{
  'en': 'Maximilian',
  'ar': 'عبدالرحمن',
};
const List<int> kSeats = <int>[0, 1, 2, 3];

/// What the seats of one case carry. [judged] are the seats the case is
/// about; seat 0 is always the player.
class Chips {
  const Chips(
    this.judged, {
    this.computer = const <int>{},
    this.away = const <int>{},
    this.flag = const <int>{},
    this.retired = const <int>{},
    this.placed = const <int>[],
  });

  final List<int> judged;
  final Set<int> computer;
  final Set<int> away;
  final Set<int> flag;
  final Set<int> retired;
  final List<int> placed;
}

const Map<String, Chips> kCases = <String, Chips>{
  'plain seat': Chips(<int>[1, 2, 3]),
  'my seat': Chips(<int>[0]),
  'computer seat': Chips(<int>[1, 2, 3], computer: <int>{1, 2, 3}),
  'away seat': Chips(<int>[1, 2, 3], away: <int>{1, 2, 3}),
  'flag': Chips(<int>[0, 1, 2, 3], flag: <int>{0, 1, 2, 3}),
  'retired seat': Chips(<int>[1, 2], retired: <int>{1, 2}),
  'computer seat with a flag': Chips(
    <int>[1, 2, 3],
    computer: <int>{1, 2, 3},
    flag: <int>{1, 2, 3},
  ),
  'away seat with a flag': Chips(
    <int>[1, 2, 3],
    away: <int>{1, 2, 3},
    flag: <int>{1, 2, 3},
  ),
  'placed seats': Chips(<int>[0, 1], flag: <int>{0, 1}, placed: <int>[0, 1]),
};

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/c803_board_chip_width_test.dart '
    '(pass the failing test name to --plain-name)';

/// One FlutterError and the name chip it was raised in, if any.
class Caught {
  Caught(this.seat, this.line);

  final int? seat;
  final String line;

  @override
  String toString() => seat == null ? line : 'seat $seat chip: $line';
}

Caught _read(FlutterErrorDetails d) {
  int? seat;
  final RegExp name = RegExp(r"board-seat-name-(\d)'");
  for (final DiagnosticsNode node
      in d.informationCollector?.call() ?? const <DiagnosticsNode>[]) {
    final Object? value = node.value;
    if (value is! DebugCreator) continue;
    value.element.visitAncestorElements((Element e) {
      final Match? m = name.firstMatch('${e.widget.key}');
      if (m != null) seat = int.parse(m.group(1)!);
      return m == null;
    });
  }
  final String where =
      RegExp(r'\w+\.dart:\d+:\d+').firstMatch(d.toString())?.group(0) ?? '';
  return Caught(seat, '${d.exceptionAsString().split('\n').first} $where');
}

Future<List<Caught>> errorsDuring(Future<void> Function() body) async {
  final List<Caught> errors = <Caught>[];
  final FlutterExceptionHandler? before = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails d) => errors.add(_read(d));
  try {
    await body();
  } finally {
    FlutterError.onError = before;
  }
  return errors;
}

Finder chipOf(int seat) => find.byKey(Key('board-seat-name-$seat'));

Finder inChip(int seat, Finder what) =>
    find.descendant(of: chipOf(seat), matching: what);

/// Every mark the case gives [seat] is still in its chip.
void expectMarks(Chips c, int seat, String what) {
  void has(Finder f, String mark, bool wanted) {
    expect(
      inChip(seat, f),
      wanted ? findsOneWidget : findsNothing,
      reason: repro('$what seat $seat: $mark on the chip, wanted $wanted'),
    );
  }

  has(find.byKey(Key('board-seat-name-$seat-mark')), 'seat mark', true);
  has(
    find.byKey(Key('board-seat-bot-$seat')),
    'computer mark',
    c.computer.contains(seat),
  );
  has(find.byKey(Key('board-seat-flag-$seat')), 'flag', c.flag.contains(seat));
  has(find.byIcon(Icons.wifi_off_rounded), 'away icon', c.away.contains(seat));
  has(
    find.byKey(Key('board-seat-out-$seat')),
    'out mark',
    c.retired.contains(seat),
  );
  has(
    find.byKey(Key('board-seat-place-$seat')),
    'place badge',
    c.placed.contains(seat),
  );
  has(find.byKey(const Key('board-seat-you')), 'you label', seat == 0);
}

// ---- the game screen -------------------------------------------------------

Future<RollTrayDrive> openScreen(
  WidgetTester tester,
  Chips c,
  String lang,
  double inset,
  List<Caught> errors,
) async {
  tester.view.physicalSize = kPhone;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final List<Map<String, Object?>> seats = <Map<String, Object?>>[
    for (final int s in kSeats)
      <String, Object?>{
        ...seatJson(s, name: kName[lang]!, connected: !c.away.contains(s)),
        if (c.flag.contains(s)) 'country': 'DE',
        if (c.computer.contains(s)) 'bot': 1,
      },
  ];
  final Map<String, Object?> turn = turnJson(
    seat: 0,
    phase: 'await_roll',
    k: 0,
  );
  final RollTrayDrive drive = await connectPlaying(
    tester,
    players: 4,
    turn: turn,
    seats: seats,
  );
  errors.addAll(
    await errorsDuring(() async {
      await mountGame(tester, drive, locale: Locale(lang), textScale: 2);
      if (c.retired.isNotEmpty || c.placed.isNotEmpty) {
        await drive.push(tester, 'room', <String, Object?>{
          ...roomData(seats: seats, turn: turn, players: 4),
          'retired': c.retired.toList(),
          'placings': c.placed,
        });
      }
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }),
  );
  return drive;
}

// ---- the board alone -------------------------------------------------------

Future<List<Caught>> mountBoard(
  WidgetTester tester,
  Chips c,
  String lang,
  double side,
) async {
  tester.view.physicalSize = const Size(600, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AppLocalizations loc = await AppLocalizations.delegate.load(
    Locale(lang),
  );
  final List<Caught> errors = await errorsDuring(() async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: Locale(lang),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<Object>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: Center(
            child: SizedBox.square(
              dimension: side,
              child: LudoBoard(
                key: const Key('c803-board'),
                tokens: <int, List<int>>{
                  for (final int s in kSeats) s: <int>[-1, -1, -1, -1],
                },
                mySeat: 0,
                youLabel: loc.seatYou,
                seatNames: <int, String>{
                  for (final int s in kSeats) s: kName[lang]!,
                },
                computerSeats: c.computer,
                awaySeats: <int, String>{
                  for (final int s in c.away) s: loc.gameSeatOffline('x'),
                },
                retiredSeats: c.retired,
                seatPlaces: <int, int>{
                  for (int i = 0; i < c.placed.length; i++) c.placed[i]: i + 1,
                },
                seatCountries: <int, String>{
                  for (final int s in c.flag) s: 'DE',
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  });
  return errors;
}

Rect onBoard(WidgetTester tester, Finder f) => tester
    .getRect(f)
    .shift(-tester.getTopLeft(find.byKey(const Key('c803-board'))));

void main() {
  setUpAll(loadAppFonts);

  group('no chip overflows on the game screen, 360x640 at text scale 2.0', () {
    for (final double inset in <double>[360, 380, 400]) {
      for (final String lang in kLangs) {
        for (final MapEntry<String, Chips> c in kCases.entries) {
          final String what = '$lang inset ${inset.toInt()} ${c.key}';
          testWidgets(what, (WidgetTester tester) async {
            final List<Caught> errors = <Caught>[];
            final RollTrayDrive drive = await openScreen(
              tester,
              c.value,
              lang,
              inset,
              errors,
            );
            final List<Caught> chipErrors = <Caught>[
              for (final Caught e in errors)
                if (c.value.judged.contains(e.seat)) e,
            ];
            expect(
              chipErrors,
              isEmpty,
              reason: repro('$what: no name chip overflow, got $chipErrors'),
            );
            for (final int seat in c.value.judged) {
              expectMarks(c.value, seat, what);
            }
            await releaseGame(tester, drive);
          });
        }
      }
    }

    // At inset 400 the board has no height left and what still overflows
    // there is not the chip (filed as X335).
    for (final double inset in <double>[360, 380]) {
      for (final String lang in kLangs) {
        final String what = '$lang inset ${inset.toInt()} whole screen';
        testWidgets(what, (WidgetTester tester) async {
          final List<Caught> errors = <Caught>[];
          final RollTrayDrive drive = await openScreen(
            tester,
            const Chips(kSeats, computer: <int>{1}, flag: <int>{0, 1}),
            lang,
            inset,
            errors,
          );
          expect(
            errors,
            isEmpty,
            reason: repro('$what: no overflow of any kind, got $errors'),
          );
          await releaseGame(tester, drive);
        });
      }
    }
  });

  group('no chip overflows at any board side', () {
    for (final double side in <double>[18, 30, 37, 45, 60, 90, 150, 240]) {
      for (final String lang in kLangs) {
        for (final MapEntry<String, Chips> c in kCases.entries) {
          final String what = '$lang side ${side.toInt()} ${c.key}';
          testWidgets(what, (WidgetTester tester) async {
            final List<Caught> errors = await mountBoard(
              tester,
              c.value,
              lang,
              side,
            );
            expect(
              errors,
              isEmpty,
              reason: repro('$what: no overflow, got $errors'),
            );
            final double cell = side / 15;
            for (final int seat in c.value.judged) {
              expectMarks(c.value, seat, what);
              final Size chip = tester.getSize(chipOf(seat));
              expect(
                chip.width,
                lessThanOrEqualTo(5.6 * cell + 0.5),
                reason: repro('$what seat $seat: chip wider than its yard'),
              );
              expect(
                chip.height,
                closeTo(0.9 * cell, 0.5),
                reason: repro('$what seat $seat: chip height ${chip.height}'),
              );
              // While any of the name is still painted, no mark has given
              // way to it.
              final double name = tester
                  .getSize(inChip(seat, find.text(kName[lang]!)))
                  .width;
              if (name > 1) {
                final double disc = 0.9 * cell * 0.84;
                for (final Finder mark in <Finder>[
                  find.byKey(Key('board-seat-name-$seat-mark')),
                  if (c.value.computer.contains(seat))
                    find.byKey(Key('board-seat-bot-$seat')),
                  if (c.value.retired.contains(seat))
                    find.byKey(Key('board-seat-out-$seat')),
                  if (c.value.away.contains(seat))
                    find.byIcon(Icons.wifi_off_rounded),
                ]) {
                  final Size size = tester.getSize(inChip(seat, mark));
                  expect(
                    size.width,
                    closeTo(disc, 0.6),
                    reason: repro(
                      '$what seat $seat: a mark shrank to $size (disc $disc) '
                      'while the name still holds $name px',
                    ),
                  );
                }
              }
            }
          });
        }
      }
    }
  });

  // Measured on the tree before this order. "Nothing moves by a pixel".
  group('at a normal board size the chips are where they were', () {
    for (final String lang in kLangs) {
      for (final MapEntry<String, Chips> c in kCases.entries) {
        final String what = '$lang side 344 ${c.key}';
        testWidgets(what, (WidgetTester tester) async {
          final List<Caught> errors = await mountBoard(
            tester,
            c.value,
            lang,
            344,
          );
          expect(errors, isEmpty, reason: repro('$what: $errors'));
          final List<String> got = <String>[
            for (final int seat in kSeats)
              '$seat ${_ltwh(onBoard(tester, chipOf(seat)))} name '
                  '${_ltwh(onBoard(tester, inChip(seat, find.text(kName[lang]!))))}',
          ];
          expect(
            got,
            kPinned['$lang ${c.key}'],
            reason: repro('$what: chip and name rects (left,top,width,height)'),
          );
        });
      }
    }
  });
}

String _ltwh(Rect r) => <double>[
  r.left,
  r.top,
  r.width,
  r.height,
].map((double v) => v.toStringAsFixed(1)).join(',');

const Map<String, List<String>> kPinned = <String, List<String>>{
  'en plain seat': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 15.5,0.0,106.5,20.6 name 43.2,1.7,72.0,17.3',
    '2 221.9,0.0,106.5,20.6 name 249.6,1.7,72.0,17.3',
    '3 221.9,323.4,106.5,20.6 name 249.6,325.0,72.0,17.3',
  ],
  'en my seat': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 15.5,0.0,106.5,20.6 name 43.2,1.7,72.0,17.3',
    '2 221.9,0.0,106.5,20.6 name 249.6,1.7,72.0,17.3',
    '3 221.9,323.4,106.5,20.6 name 249.6,325.0,72.0,17.3',
  ],
  'en computer seat': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 5.1,0.0,127.3,20.6 name 53.6,1.7,72.0,17.3',
    '2 211.5,0.0,127.3,20.6 name 260.0,1.7,72.0,17.3',
    '3 211.5,323.4,127.3,20.6 name 260.0,325.0,72.0,17.3',
  ],
  'en away seat': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 5.1,0.0,127.3,20.6 name 32.8,1.7,72.0,17.3',
    '2 211.5,0.0,127.3,20.6 name 239.2,1.7,72.0,17.3',
    '3 211.5,323.4,127.3,20.6 name 239.2,325.0,72.0,17.3',
  ],
  'en flag': <String>[
    '0 4.6,323.4,128.4,20.6 name 50.7,326.7,58.2,14.0',
    '1 6.1,0.0,125.4,20.6 name 55.1,1.8,69.5,17.0',
    '2 212.5,0.0,125.4,20.6 name 261.5,1.8,69.5,17.0',
    '3 212.5,323.4,125.4,20.6 name 261.5,325.2,69.5,17.0',
  ],
  'en retired seat': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 5.1,0.0,127.3,20.6 name 32.8,1.7,72.0,17.3',
    '2 211.5,0.0,127.3,20.6 name 239.2,1.7,72.0,17.3',
    '3 221.9,323.4,106.5,20.6 name 249.6,325.0,72.0,17.3',
  ],
  'en computer seat with a flag': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 4.6,0.0,128.4,20.6 name 71.5,3.3,54.7,14.0',
    '2 211.0,0.0,128.4,20.6 name 277.9,3.3,54.7,14.0',
    '3 211.0,323.4,128.4,20.6 name 277.9,326.7,54.7,14.0',
  ],
  'en away seat with a flag': <String>[
    '0 5.2,323.4,127.2,20.6 name 32.8,325.0,72.0,17.3',
    '1 4.6,0.0,128.4,20.6 name 50.7,3.3,54.7,14.0',
    '2 211.0,0.0,128.4,20.6 name 257.1,3.3,54.7,14.0',
    '3 211.0,323.4,128.4,20.6 name 257.1,326.7,54.7,14.0',
  ],
  'en placed seats': <String>[
    '0 4.6,323.4,128.4,20.6 name 50.7,326.7,37.4,14.0',
    '1 4.6,0.0,128.4,20.6 name 50.7,3.3,54.7,14.0',
    '2 221.9,0.0,106.5,20.6 name 249.6,1.7,72.0,17.3',
    '3 221.9,323.4,106.5,20.6 name 249.6,325.0,72.0,17.3',
  ],
  'ar plain seat': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 23.4,0.0,90.8,20.6 name 30.3,1.7,56.3,17.3',
    '2 229.8,0.0,90.8,20.6 name 236.7,1.7,56.3,17.3',
    '3 229.8,323.4,90.8,20.6 name 236.7,325.0,56.3,17.3',
  ],
  'ar my seat': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 23.4,0.0,90.8,20.6 name 30.3,1.7,56.3,17.3',
    '2 229.8,0.0,90.8,20.6 name 236.7,1.7,56.3,17.3',
    '3 229.8,323.4,90.8,20.6 name 236.7,325.0,56.3,17.3',
  ],
  'ar computer seat': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 13.0,0.0,111.6,20.6 name 19.9,1.7,56.3,17.3',
    '2 219.4,0.0,111.6,20.6 name 226.3,1.7,56.3,17.3',
    '3 219.4,323.4,111.6,20.6 name 226.3,325.0,56.3,17.3',
  ],
  'ar away seat': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 13.0,0.0,111.6,20.6 name 40.6,1.7,56.3,17.3',
    '2 219.4,0.0,111.6,20.6 name 247.0,1.7,56.3,17.3',
    '3 219.4,323.4,111.6,20.6 name 247.0,325.0,56.3,17.3',
  ],
  'ar flag': <String>[
    '0 5.9,323.4,125.9,20.6 name 27.4,325.2,55.1,17.0',
    '1 12.4,0.0,112.9,20.6 name 19.2,1.7,56.3,17.3',
    '2 218.8,0.0,112.9,20.6 name 225.6,1.7,56.3,17.3',
    '3 218.8,323.4,112.9,20.6 name 225.6,325.0,56.3,17.3',
  ],
  'ar retired seat': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 13.0,0.0,111.6,20.6 name 40.6,1.7,56.3,17.3',
    '2 219.4,0.0,111.6,20.6 name 247.0,1.7,56.3,17.3',
    '3 229.8,323.4,90.8,20.6 name 236.7,325.0,56.3,17.3',
  ],
  'ar computer seat with a flag': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 6.8,0.0,124.1,20.6 name 13.6,2.8,49.1,15.0',
    '2 213.2,0.0,124.1,20.6 name 220.0,2.8,49.1,15.0',
    '3 213.2,323.4,124.1,20.6 name 220.0,326.2,49.1,15.0',
  ],
  'ar away seat with a flag': <String>[
    '0 12.6,323.4,112.4,20.6 name 41.1,325.0,56.3,17.3',
    '1 6.8,0.0,124.1,20.6 name 34.4,2.8,49.1,15.0',
    '2 213.2,0.0,124.1,20.6 name 240.8,2.8,49.1,15.0',
    '3 213.2,323.4,124.1,20.6 name 240.8,326.2,49.1,15.0',
  ],
  'ar placed seats': <String>[
    '0 4.6,323.4,128.4,20.6 name 46.9,326.7,40.0,14.0',
    '1 6.8,0.0,124.1,20.6 name 34.4,2.8,49.1,15.0',
    '2 229.8,0.0,90.8,20.6 name 236.7,1.7,56.3,17.3',
    '3 229.8,323.4,90.8,20.6 name 236.7,325.0,56.3,17.3',
  ],
};
