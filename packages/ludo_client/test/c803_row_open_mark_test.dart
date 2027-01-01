// Order 803 ruling 4 (X313): a league or friend row shows that it opens.
//
// The league and profile screens are mounted over the c721 fakes with the
// app theme and fonts. "End" is the right in English and the left in Arabic.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/directional_icon.dart';
import 'package:ludo_client/src/hidden_players.dart';
import 'package:ludo_client/src/home_brand.dart' show HomeColors;
import 'package:ludo_client/src/league_screen.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';
import 'support/end_card_chat_harness.dart' show loadAppFonts;

const String kKey = 'KEY-c803-marks-0123456789abcdefghijklmnop';
const String kKarimId = '0123456789abcdef';
const String kZozoId = '1123456789abcdef';
const String kLongId = '2123456789abcdef';
const String kLongName = 'WWWWWWWWWWWWWWWWWWWW';
const Key kLeagueMark = Key('league-row-open-mark');

Key friendMark(String id) => Key('profile-friend-open-mark-$id');
Key friendOpen(String id) => Key('profile-friend-open-$id');

const List<String> kLangs = <String>['en', 'ar'];

/// (rank, name, level, points). Rank 2 is the player. The points differ in
/// width on purpose.
const List<(int, String, int, int)> kRows = <(int, String, int, int)>[
  (1, 'Karim', 4, 104340),
  (2, 'Layla', 3, 120),
  (3, 'Zozo', 2, 7),
  (4, kLongName, 12, 5),
];

const List<(String, String, int)> kFriends = <(String, String, int)>[
  (kKarimId, 'Karim', 5),
  (kZozoId, 'Zozo', 2),
  (kLongId, kLongName, 12),
];

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/c803_row_open_mark_test.dart '
    '(pass the failing test name to --plain-name)';

Future<C721Parts> signedIn(WidgetTester tester) async {
  final C721Parts p = C721Parts();
  p.http.setRoute(
    '/auth/google',
    200,
    jsonEncode(<String, Object?>{'name': 'Layla', 'account_key': kKey}),
  );
  await tester.runAsync(() async {
    await p.service.load();
    await p.service.signIn();
  });
  p.http.setRoute(
    '/account/league',
    200,
    jsonEncode(<String, Object?>{
      'week': '2026-W52',
      'ends_ms': 1798761600000,
      'seconds_left': 3 * 86400,
      'league': 2,
      'players': kRows.length,
      'rows': <Object?>[
        for (final (int rank, String name, int level, int points) in kRows)
          <String, Object?>{
            'rank': rank,
            'name': name,
            'level': level,
            'points': points,
            if (rank == 2) 'me': true,
          },
      ],
      'me': <String, Object?>{'rank': 2, 'points': 120},
      'last_week': null,
    }),
  );
  p.http.setRoute(
    '/account/profile',
    200,
    jsonEncode(<String, Object?>{
      'name': 'Layla',
      'friend_code': 'K7M2Q9XA',
      'level': 3,
      'points': 230,
      'next_level_points': 450,
      'wins': 4,
      'losses': 2,
      'games': 6,
      'history': <Object?>[],
    }),
  );
  p.http.setRoute(
    '/account/friends',
    200,
    jsonEncode(<String, Object?>{
      'friends': <Object?>[
        for (final (String id, String name, int level) in kFriends)
          <String, Object?>{'id': id, 'name': name, 'level': level},
      ],
    }),
  );
  return p;
}

Future<void> mount(
  WidgetTester tester, {
  required bool league,
  required String lang,
  double scale = 1.0,
}) async {
  final C721Parts p = await signedIn(tester);
  // Tall, so every row is built; the width is the phone's.
  tester.view.physicalSize = const Size(360, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: league
          ? LeagueScreen(account: p.service)
          : ProfileScreen(account: p.service),
    ),
  );
  for (int i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    league
        ? find.byKey(const Key('league-row-1'))
        : find.byKey(friendOpen(kKarimId)),
    findsOneWidget,
    reason: repro('$lang scale $scale: the rows are on screen'),
  );
}

Finder row(int rank) => find.byKey(Key('league-row-$rank'));

Finder inRow(int rank, Finder what) =>
    find.descendant(of: row(rank), matching: what);

Rect pointsOf(WidgetTester tester, int rank) =>
    tester.getRect(inRow(rank, find.byKey(const Key('league-row-points'))));

/// [mark] is the quiet chevron of the ruling.
void expectChevron(
  WidgetTester tester,
  Finder mark,
  String lang,
  String scenario,
) {
  expect(
    find.descendant(
      of: mark,
      matching: find.byType(DirectionalIcon),
      matchRoot: true,
    ),
    findsOneWidget,
    reason: repro('$scenario: expected a DirectionalIcon'),
  );
  final Finder icon = find.descendant(
    of: mark,
    matching: find.byType(Icon),
    matchRoot: true,
  );
  expect(icon, findsOneWidget, reason: repro('$scenario: one Icon'));
  final Icon drawn = tester.widget<Icon>(icon);
  expect(
    drawn.icon,
    Icons.chevron_right_rounded,
    reason: repro('$scenario: glyph ${drawn.icon}'),
  );
  expect(
    drawn.color,
    HomeColors.night.withValues(alpha: 0.6),
    reason: repro('$scenario: HomeColors.night at 0.6, got ${drawn.color}'),
  );
  expect(
    tester.getSize(icon),
    const Size(20, 20),
    reason: repro('$scenario: 20 dp, got ${tester.getSize(icon)}'),
  );
  // Net mirroring of the painted glyph: its own for matchTextDirection and
  // every flip above it. Two flips read as none.
  final bool mirrored =
      tester
          .renderObject(
            find.descendant(of: icon, matching: find.byType(RichText)),
          )
          .getTransformTo(null)
          .entry(0, 0) <
      0;
  expect(
    mirrored,
    lang == 'ar',
    reason: repro('$scenario: mirrored ${lang == 'ar'} wanted, got $mirrored'),
  );
}

/// [a] lies wholly on the end side of [b].
bool isAfter(Rect a, Rect b, String lang) =>
    lang == 'ar' ? a.right <= b.left + 0.5 : a.left >= b.right - 0.5;

void main() {
  setUpAll(loadAppFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await hiddenPlayers.load();
  });

  group('league rows that open carry the mark, mine does not', () {
    for (final String lang in kLangs) {
      for (final double scale in <double>[1.0, 2.0]) {
        final String what = '$lang scale $scale';

        testWidgets('one chevron at the end of every other row, $what', (
          WidgetTester tester,
        ) async {
          await mount(tester, league: true, lang: lang, scale: scale);
          for (final int rank in <int>[1, 3, 4]) {
            final Finder mark = inRow(rank, find.byKey(kLeagueMark));
            expect(
              mark,
              findsOneWidget,
              reason: repro('$what: rank $rank wants league-row-open-mark'),
            );
            expectChevron(tester, mark, lang, '$what rank $rank');
            final Rect m = tester.getRect(mark);
            expect(
              isAfter(m, pointsOf(tester, rank), lang),
              isTrue,
              reason: repro(
                '$what rank $rank: the mark ends the row, mark $m, points '
                '${pointsOf(tester, rank)}',
              ),
            );
            final Rect r = tester.getRect(row(rank));
            expect(
              r.contains(m.topLeft) && r.contains(m.bottomRight),
              isTrue,
              reason: repro('$what rank $rank: mark $m inside row $r'),
            );
          }
          expect(
            find.byKey(kLeagueMark),
            findsNWidgets(3),
            reason: repro('$what: three rows open, so three marks'),
          );
          expect(
            inRow(2, find.byKey(kLeagueMark)),
            findsNothing,
            reason: repro('$what: my own row does not open'),
          );
          expect(
            inRow(2, find.byIcon(Icons.chevron_right_rounded)),
            findsNothing,
            reason: repro('$what: no chevron of any kind on my row'),
          );
        });

        testWidgets('points end on one line in every row, $what', (
          WidgetTester tester,
        ) async {
          await mount(tester, league: true, lang: lang, scale: scale);
          final Map<int, double> edges = <int, double>{
            for (final int rank in <int>[1, 2, 3, 4])
              rank: lang == 'ar'
                  ? pointsOf(tester, rank).left
                  : pointsOf(tester, rank).right,
          };
          for (final int rank in edges.keys) {
            expect(
              edges[rank],
              closeTo(edges[1]!, 0.5),
              reason: repro('$what: points end edges by rank $edges'),
            );
          }
        });

        testWidgets('names stay inside their row, $what', (
          WidgetTester tester,
        ) async {
          await mount(tester, league: true, lang: lang, scale: scale);
          expect(
            tester.takeException(),
            isNull,
            reason: repro('$what: league overflow'),
          );
          for (final (int rank, String name, _, _) in kRows) {
            final Finder text = inRow(rank, find.text(name));
            final Rect n = tester.getRect(text);
            expect(
              isAfter(pointsOf(tester, rank), n, lang),
              isTrue,
              reason: repro(
                '$what rank $rank: name $n must end before points '
                '${pointsOf(tester, rank)}',
              ),
            );
          }
        });
      }

      testWidgets('the mark is not spoken, $lang', (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        await mount(tester, league: true, lang: lang);
        final AppLocalizations loc = await AppLocalizations.delegate.load(
          Locale(lang),
        );
        for (final (int rank, String name, int level, int points) in kRows) {
          if (rank == 2) continue;
          final SemanticsNode node = tester.getSemantics(row(rank));
          expect(
            node.label,
            loc.leagueRowSpoken(rank, name, level, points),
            reason: repro('$lang rank $rank: the spoken sentence is unchanged'),
          );
          expect(
            node.childrenCount,
            0,
            reason: repro('$lang rank $rank: nothing else to focus in the row'),
          );
        }
        expect(
          find.byKey(kLeagueMark),
          findsNWidgets(3),
          reason: repro('$lang: the marks this case is about'),
        );
        semantics.dispose();
      });
    }

    for (final String lang in kLangs) {
      for (final (double scale, bool star) in const <(double, bool)>[
        (1.0, true),
        (1.3, true),
        (1.31, false),
        (2.0, false),
      ]) {
        testWidgets('the star ${star ? 'stays' : 'goes'}, $lang scale $scale', (
          WidgetTester tester,
        ) async {
          await mount(tester, league: true, lang: lang, scale: scale);
          for (final int rank in <int>[1, 2, 3, 4]) {
            expect(
              inRow(rank, find.byIcon(Icons.star_rounded)),
              star ? findsOneWidget : findsNothing,
              reason: repro('$lang scale $scale rank $rank: star $star'),
            );
            expect(
              inRow(rank, find.byKey(const Key('league-row-points'))),
              findsOneWidget,
              reason: repro('$lang scale $scale rank $rank: the number stays'),
            );
          }
        });
      }
    }

    testWidgets('a hidden player still opens, so keeps the mark', (
      WidgetTester tester,
    ) async {
      await hiddenPlayers.hide(name: 'Karim');
      await mount(tester, league: true, lang: 'en');
      expect(
        inRow(1, find.text('Karim')),
        findsNothing,
        reason: repro('Karim is hidden'),
      );
      expect(
        inRow(1, find.byKey(kLeagueMark)),
        findsOneWidget,
        reason: repro('hidden rank 1 still opens'),
      );
    });

    testWidgets('a tap on the mark opens the player', (
      WidgetTester tester,
    ) async {
      await mount(tester, league: true, lang: 'en');
      final Finder mark = inRow(3, find.byKey(kLeagueMark));
      expect(mark, findsOneWidget, reason: repro('rank 3 mark to tap'));
      await tester.tap(mark);
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const Key('player-sheet')),
        findsOneWidget,
        reason: repro('tap on the rank 3 mark'),
      );
    });
  });

  group('friend rows carry the mark before the remove button', () {
    for (final String lang in kLangs) {
      for (final double scale in <double>[1.0, 2.0]) {
        final String what = '$lang scale $scale';

        testWidgets('one chevron per friend, $what', (
          WidgetTester tester,
        ) async {
          await mount(tester, league: false, lang: lang, scale: scale);
          for (final (String id, String name, _) in kFriends) {
            final Finder mark = find.byKey(friendMark(id));
            expect(
              mark,
              findsOneWidget,
              reason: repro('$what: $name wants profile-friend-open-mark-$id'),
            );
            expect(
              find.descendant(of: find.byKey(friendOpen(id)), matching: mark),
              findsOneWidget,
              reason: repro('$what: $name mark is in the tappable part'),
            );
            expectChevron(tester, mark, lang, '$what $name');
            final Rect m = tester.getRect(mark);
            final Rect remove = tester.getRect(
              find.byKey(Key('profile-remove-$id')),
            );
            expect(
              isAfter(remove, m, lang),
              isTrue,
              reason: repro('$what $name: mark $m before remove $remove'),
            );
            final Rect words = tester.getRect(
              find.descendant(
                of: find.byKey(friendOpen(id)),
                matching: find.text(name),
              ),
            );
            expect(
              isAfter(m, words, lang),
              isTrue,
              reason: repro('$what $name: name $words before mark $m'),
            );
            final Rect open = tester.getRect(find.byKey(friendOpen(id)));
            expect(
              lang == 'ar' ? m.left - open.left : open.right - m.right,
              closeTo(0, 12),
              reason: repro('$what $name: mark $m at the end of $open'),
            );
          }
        });

        testWidgets('friend names do not overflow, $what', (
          WidgetTester tester,
        ) async {
          await mount(tester, league: false, lang: lang, scale: scale);
          expect(
            tester.takeException(),
            isNull,
            reason: repro('$what: profile overflow'),
          );
          for (final (String id, String name, _) in kFriends) {
            final Finder open = find.byKey(friendOpen(id));
            final Finder text = find.descendant(
              of: open,
              matching: find.text(name),
            );
            final RenderParagraph p = tester.renderObject<RenderParagraph>(
              find.descendant(of: text, matching: find.byType(RichText)),
            );
            final Rect area = tester.getRect(open);
            final Rect n = tester.getRect(text);
            expect(
              n.left >= area.left - 0.5 && n.right <= area.right + 0.5,
              isTrue,
              reason: repro(
                '$what $name: name $n inside $area, maxLines ${p.maxLines}',
              ),
            );
          }
        });
      }

      testWidgets('the mark is not spoken, $lang', (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        await mount(tester, league: false, lang: lang);
        final AppLocalizations loc = await AppLocalizations.delegate.load(
          Locale(lang),
        );
        for (final (String id, String name, int level) in kFriends) {
          expect(
            find.byKey(friendMark(id)),
            findsOneWidget,
            reason: repro('$lang: $name mark'),
          );
          final SemanticsNode node = tester.getSemantics(
            find.byKey(friendOpen(id)),
          );
          expect(
            node.label,
            '$name\n${loc.profileLevel(level)}',
            reason: repro('$lang $name: name and level, nothing more'),
          );
        }
        semantics.dispose();
      });
    }

    testWidgets('a tap on the mark opens, the remove button does not', (
      WidgetTester tester,
    ) async {
      await mount(tester, league: false, lang: 'en');
      final Finder mark = find.byKey(friendMark(kZozoId));
      expect(mark, findsOneWidget, reason: repro('Zozo mark to tap'));
      await tester.ensureVisible(mark);
      await tester.tap(mark);
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const Key('player-sheet')),
        findsOneWidget,
        reason: repro('tap on the Zozo mark'),
      );
    });

    testWidgets('a hidden friend still opens, so keeps the mark', (
      WidgetTester tester,
    ) async {
      await hiddenPlayers.hide(name: 'Karim');
      await mount(tester, league: false, lang: 'en');
      expect(
        find.byKey(friendMark(kKarimId)),
        findsOneWidget,
        reason: repro('hidden Karim still opens'),
      );
    });
  });
}
