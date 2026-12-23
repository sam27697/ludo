// X308, client half: the weekly league of docs/PROTOCOL.md section 51.3,
// opened from the profile.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/l10n/gen/app_localizations_ar.dart';
import 'package:ludo_client/l10n/gen/app_localizations_en.dart';
import 'package:ludo_client/src/account_record.dart';
import 'package:ludo_client/src/league_screen.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';

const String kKey = 'KEY-x308-league-0123456789abcdefghijklmno';
const String kPhoto = '0123456789abcdef0123456789abcdef';

Map<String, Object?> row(
  int rank,
  String name, {
  int level = 3,
  int points = 100,
  String? photo,
  bool me = false,
}) => <String, Object?>{
  'rank': rank,
  'name': name,
  'level': level,
  'points': points,
  'photo': ?photo,
  if (me) 'me': true,
};

Map<String, Object?> leagueBody({
  int league = 2,
  int players = 3,
  int secondsLeft = 3 * 86400 + 3600,
  List<Map<String, Object?>>? rows,
  Object? me = const <String, Object?>{'rank': 2, 'points': 120},
  Object? lastWeek,
}) => <String, Object?>{
  'week': '2026-W51',
  'ends_ms': 1766361600000,
  'seconds_left': secondsLeft,
  'league': league,
  'players': players,
  'rows':
      rows ??
      <Map<String, Object?>>[
        row(1, 'Karim', level: 4, points: 340, photo: kPhoto),
        row(2, 'Layla', level: 3, points: 120, me: true),
        row(3, 'Zozo', level: 3, points: 40),
      ],
  'me': me,
  'last_week': lastWeek,
};

Future<C721Parts> signedIn(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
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
  return p;
}

Widget app(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
}

Future<C721Parts> pumpLeague(
  WidgetTester tester,
  Map<String, Object?> body, {
  Locale locale = const Locale('en'),
}) async {
  final C721Parts p = await signedIn(tester);
  p.http.setRoute('/account/league', 200, jsonEncode(body));
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    app(LeagueScreen(account: p.service), locale: locale),
  );
  await tester.pumpAndSettle();
  return p;
}

String textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data!;

void main() {
  group('reading the answer', () {
    test('a full answer', () {
      final LeagueTable table = readLeagueTable(
        leagueBody(
          lastWeek: <String, Object?>{
            'week': '2026-W50',
            'league': 1,
            'rank': 4,
            'players': 12,
            'points': 75,
          },
        ),
      )!;
      expect(table.week, '2026-W51');
      expect(table.league, 2);
      expect(table.players, 3);
      expect(table.rows.map((LeagueRow r) => r.rank), <int>[1, 2, 3]);
      expect(table.rows.first.photo, kPhoto);
      expect(table.rows[1].me, isTrue);
      expect(table.rows[2].me, isFalse);
      expect(table.me!.rank, 2);
      expect(table.me!.points, 120);
      expect(table.lastWeek!.rank, 4);
      expect(table.move, LeagueMove.up);
    });

    test('nulls, the 30 row cap, a bad photo id and a past deadline', () {
      final LeagueTable table = readLeagueTable(
        leagueBody(
          me: null,
          secondsLeft: -5,
          rows: <Map<String, Object?>>[
            for (int i = 1; i <= 34; i++)
              row(i, 'P$i', photo: i == 1 ? '../x' : null),
          ],
        ),
      )!;
      expect(table.me, isNull);
      expect(table.lastWeek, isNull);
      expect(table.move, LeagueMove.none);
      expect(table.rows, hasLength(kLeagueMaxRows));
      expect(table.rows.first.photo, isNull);
      expect(table.secondsLeft, 0);
    });

    test('league moves compare with last week', () {
      LeagueMove move(int now, int before) => readLeagueTable(
        leagueBody(
          league: now,
          lastWeek: <String, Object?>{
            'week': '2026-W50',
            'league': before,
            'rank': 1,
            'players': 2,
            'points': 10,
          },
        ),
      )!.move;
      expect(move(3, 2), LeagueMove.up);
      expect(move(2, 3), LeagueMove.down);
      expect(move(4, 4), LeagueMove.same);
    });

    test('malformed answers are refused', () {
      expect(readLeagueTable(<String, Object?>{}), isNull);
      expect(readLeagueTable(leagueBody(me: 'first')), isNull);
      expect(
        readLeagueTable(leagueBody(me: <String, Object?>{'rank': 1})),
        isNull,
      );
      expect(
        readLeagueTable(
          leagueBody(lastWeek: <String, Object?>{'week': '2026-W50'}),
        ),
        isNull,
      );
      expect(
        readLeagueTable(
          leagueBody(
            rows: <Map<String, Object?>>[
              <String, Object?>{'rank': 1, 'name': 'X'},
            ],
          ),
        ),
        isNull,
      );
    });

    test('time left: days, then hours, then minutes', () {
      final AppLocalizations en = AppLocalizationsEn();
      expect(leagueTimeLeft(en, 3 * 86400 + 5), '3 days left');
      expect(leagueTimeLeft(en, 2 * 86400), '2 days left');
      expect(leagueTimeLeft(en, 2 * 86400 - 1), '47 hours left');
      expect(leagueTimeLeft(en, 3600), '1 hour left');
      expect(leagueTimeLeft(en, 3599), '60 minutes left');
      expect(leagueTimeLeft(en, 61), '2 minutes left');
      expect(leagueTimeLeft(en, 1), '1 minute left');
      expect(leagueTimeLeft(en, 0), '0 minutes left');
      expect(leagueTimeLeft(en, -9), '0 minutes left');
    });

    test('every band has a name and its levels in both languages', () {
      final AppLocalizations en = AppLocalizationsEn();
      final AppLocalizations ar = AppLocalizationsAr();
      expect(
        <String>[for (int l = 1; l <= 5; l++) leagueNameOf(en, l)],
        <String>[
          'Rookie league',
          'Bronze league',
          'Silver league',
          'Gold league',
          'Jewel league',
        ],
      );
      expect(en.leagueLevels('1'), 'Levels 1 and 2');
      expect(en.leagueLevels('5'), 'Level 10 and up');
      final Set<String> arNames = <String>{
        for (int l = 1; l <= 5; l++) leagueNameOf(ar, l),
      };
      expect(arNames, hasLength(5));
      for (int l = 1; l <= 5; l++) {
        expect(leagueNameOf(ar, l), isNot(leagueNameOf(en, l)));
      }
    });
  });

  group('the screen', () {
    testWidgets('ranks, the own row, league name and time left', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await pumpLeague(tester, leagueBody());
      final HttpCall call = p.http.to('/account/league').single;
      expect(call.method, 'GET');
      expect(call.bearer, kKey);

      expect(textOf(tester, const Key('league-name')), 'Bronze league');
      expect(
        textOf(tester, const Key('league-levels')),
        'Levels 3 and 4 · 3 players',
      );
      expect(textOf(tester, const Key('league-time-left')), '3 days left');
      for (final int rank in <int>[1, 2, 3]) {
        final Finder tile = find.byKey(Key('league-row-$rank'));
        expect(tile, findsOneWidget);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: tile,
                  matching: find.byKey(const Key('league-row-rank')),
                ),
              )
              .data,
          '$rank',
        );
      }
      // Only Layla's row is marked as the player's own.
      expect(find.byKey(const Key('league-row-me')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('league-row-2')),
          matching: find.byKey(const Key('league-row-you')),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('league-row-you')), findsOneWidget);
      expect(find.byKey(const Key('league-me')), findsOneWidget);
      expect(find.text('You are in place 2 of 3'), findsOneWidget);
      expect(find.text('120 points this week'), findsOneWidget);
      expect(find.byKey(const Key('league-empty')), findsNothing);
      // Karim's photo comes from the immutable photo address.
      final Image photo = tester.widget<Image>(
        find.descendant(
          of: find.byKey(const Key('league-row-1')),
          matching: find.byKey(const Key('photo-avatar-image')),
        ),
      );
      expect(
        ((photo.image as ResizeImage).imageProvider as NetworkImage).url,
        kC721Origin.resolve('/photo/$kPhoto.webp').toString(),
      );
      // No game last week.
      expect(find.byKey(const Key('league-move-none')), findsOneWidget);
      expect(find.text('No games last week.'), findsOneWidget);
    });

    testWidgets('TalkBack hears each row as one sentence', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await pumpLeague(tester, leagueBody());
      expect(
        tester.getSemantics(find.byKey(const Key('league-row-1'))),
        matchesSemantics(
          label: 'Place 1, Karim, level 4, points this week: 340',
          isButton: true,
          hasTapAction: true,
          onTapHint: 'open this player',
        ),
      );
      expect(
        tester.getSemantics(find.byKey(const Key('league-row-2'))),
        matchesSemantics(
          label: 'Place 2, Layla, that is you, level 3, points this week: 120',
        ),
      );
      semantics.dispose();
    });

    testWidgets('not in the table yet: the empty state', (
      WidgetTester tester,
    ) async {
      await pumpLeague(
        tester,
        leagueBody(
          league: 1,
          players: 0,
          me: null,
          rows: <Map<String, Object?>>[],
        ),
      );
      expect(find.byKey(const Key('league-empty')), findsOneWidget);
      expect(find.text("You are not in this week's table yet"), findsOneWidget);
      expect(
        find.text(
          'Finish a game while signed in and you join the Rookie league table.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('league-me')), findsNothing);
      expect(find.byKey(const Key('league-no-rows')), findsOneWidget);
      expect(find.byKey(const Key('league-row-me')), findsNothing);
    });

    testWidgets('last week: up, down and the same league', (
      WidgetTester tester,
    ) async {
      Map<String, Object?> last(int league) => <String, Object?>{
        'week': '2026-W50',
        'league': league,
        'rank': 4,
        'players': 12,
        'points': 75,
      };
      await pumpLeague(tester, leagueBody(league: 3, lastWeek: last(2)));
      expect(find.byKey(const Key('league-move-up')), findsOneWidget);
      expect(find.text('Moved up to the Silver league'), findsOneWidget);
      expect(
        textOf(tester, const Key('league-last-result')),
        'Place 4 of 12 in the Bronze league · 75 points',
      );

      await tester.pumpWidget(const SizedBox());
      await pumpLeague(tester, leagueBody(league: 1, lastWeek: last(2)));
      expect(find.byKey(const Key('league-move-down')), findsOneWidget);
      expect(find.text('Moved down to the Rookie league'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await pumpLeague(tester, leagueBody(league: 2, lastWeek: last(2)));
      expect(find.byKey(const Key('league-move-same')), findsOneWidget);
      expect(find.text('Stayed in the Bronze league'), findsOneWidget);
    });

    testWidgets('the time left counts down while the screen is open', (
      WidgetTester tester,
    ) async {
      await pumpLeague(tester, leagueBody(secondsLeft: 3600));
      expect(textOf(tester, const Key('league-time-left')), '1 hour left');
      // The countdown runs on a real stopwatch.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      await tester.pump(kLeagueTick);
      expect(textOf(tester, const Key('league-time-left')), '60 minutes left');
    });

    testWidgets('a failed load says so and retries', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.errorAnswer('/account/league', 500, 'OOPS');
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(LeagueScreen(account: p.service)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('league-problem-failed')), findsOneWidget);
      p.http.setRoute('/account/league', 200, jsonEncode(leagueBody()));
      await tester.tap(find.byKey(const Key('league-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('league-row-1')), findsOneWidget);
      expect(p.http.to('/account/league'), hasLength(2));
    });

    testWidgets('Arabic, right to left', (WidgetTester tester) async {
      final AppLocalizations ar = AppLocalizationsAr();
      await pumpLeague(
        tester,
        leagueBody(
          lastWeek: <String, Object?>{
            'week': '2026-W50',
            'league': 1,
            'rank': 4,
            'players': 12,
            'points': 75,
          },
        ),
        locale: const Locale('ar'),
      );
      final Finder name = find.byKey(const Key('league-name'));
      expect(tester.widget<Text>(name).data, leagueNameOf(ar, 2));
      expect(Directionality.of(tester.element(name)), TextDirection.rtl);
      expect(
        textOf(tester, const Key('league-time-left')),
        ar.leagueDaysLeft(3),
      );
      expect(find.text(ar.leagueMovedUp(leagueNameOf(ar, 2))), findsOneWidget);
      expect(find.text(ar.leagueYou), findsOneWidget);
      // Right to left: the rank sits right of the name.
      final Finder me = find.byKey(const Key('league-row-2'));
      final double rankX = tester
          .getCenter(
            find.descendant(
              of: me,
              matching: find.byKey(const Key('league-row-rank')),
            ),
          )
          .dx;
      final double nameX = tester
          .getCenter(find.descendant(of: me, matching: find.text('Layla')))
          .dx;
      expect(rankX, greaterThan(nameX));
    });
  });

  testWidgets('the profile opens the league', (WidgetTester tester) async {
    final C721Parts p = await signedIn(tester);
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
      jsonEncode(<String, Object?>{'friends': <Object?>[]}),
    );
    p.http.setRoute('/account/league', 200, jsonEncode(leagueBody()));
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(ProfileScreen(account: p.service)));
    await tester.pumpAndSettle();
    expect(p.http.to('/account/league'), isEmpty);
    expect(find.text('Weekly league'), findsOneWidget);
    await tester.tap(find.byKey(const Key('profile-league')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('league-screen')), findsOneWidget);
    expect(p.http.to('/account/league'), hasLength(1));
    await tester.tap(find.byKey(const Key('league-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('league-screen')), findsNothing);
  });
}
