// Order 803 ruling 5 (X334): a directional icon is mirrored exactly once in
// right to left, and never in left to right.
//
// The measure is what reaches the screen: the transform from the painted
// glyph to the window, which takes in the mirroring Icon applies itself for
// IconData.matchTextDirection and every flip above it. Two flips read as none.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/directional_icon.dart';
import 'package:ludo_client/src/league_screen.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c701_harness.dart';
import 'support/c721_fakes.dart';
import 'support/home_flow.dart';

const String kKey = 'KEY-c803-arrows-0123456789abcdefghijklmn';
const List<String> kLangs = <String>['en', 'ar'];

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/c803_directional_icon_test.dart '
    '(pass the failing test name to --plain-name)';

/// True when the one glyph under [icon] is painted mirrored.
bool paintedMirrored(WidgetTester tester, Finder icon, String what) {
  final Finder glyph = find.descendant(
    of: icon,
    matching: find.byType(RichText),
  );
  expect(glyph, findsOneWidget, reason: repro('$what: one glyph painted'));
  return tester.renderObject(glyph).getTransformTo(null).entry(0, 0) < 0;
}

void expectMirrored(
  WidgetTester tester,
  Finder icon,
  bool wanted,
  String what,
) {
  expect(icon, findsOneWidget, reason: repro('$what: the icon'));
  final bool got = paintedMirrored(tester, icon, what);
  expect(
    got,
    wanted,
    reason: repro(
      '$what: expected ${wanted ? 'mirrored' : 'as designed'}, painted '
      '${got ? 'mirrored' : 'as designed'}',
    ),
  );
}

Widget app(Widget home, String lang) => MaterialApp(
  locale: Locale(lang),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<C721Parts> signedIn(WidgetTester tester, {int lastLeague = 1}) async {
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
  p.http.setRoute(
    '/account/league',
    200,
    jsonEncode(<String, Object?>{
      'week': '2026-W52',
      'ends_ms': 1798761600000,
      'seconds_left': 3 * 86400,
      'league': 2,
      'players': 1,
      'rows': <Object?>[
        <String, Object?>{
          'rank': 1,
          'name': 'Layla',
          'level': 3,
          'points': 120,
          'me': true,
        },
      ],
      'me': <String, Object?>{'rank': 1, 'points': 120},
      'last_week': <String, Object?>{
        'week': '2026-W51',
        'league': lastLeague,
        'rank': 4,
        'players': 12,
        'points': 75,
      },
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
    jsonEncode(<String, Object?>{'friends': <Object?>[]}),
  );
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  return p;
}

void main() {
  group('DirectionalIcon mirrors once in right to left', () {
    // The two kinds of glyph; the flag is checked so the cases stay honest.
    const List<(String, IconData, bool)> glyphs = <(String, IconData, bool)>[
      ('arrow_back_rounded', Icons.arrow_back_rounded, true),
      ('chevron_right_rounded', Icons.chevron_right_rounded, true),
      ('login_rounded', Icons.login_rounded, false),
      ('logout_rounded', Icons.logout_rounded, false),
    ];
    for (final (String name, IconData data, bool self) in glyphs) {
      for (final TextDirection ambient in TextDirection.values) {
        for (final TextDirection? own in <TextDirection?>[
          null,
          ...TextDirection.values,
        ]) {
          final TextDirection used = own ?? ambient;
          final String what =
              '$name, ambient ${ambient.name}, textDirection ${own?.name}';
          testWidgets(what, (WidgetTester tester) async {
            expect(
              data.matchTextDirection,
              self,
              reason: repro('$what: matchTextDirection of the glyph'),
            );
            await tester.pumpWidget(
              Directionality(
                textDirection: ambient,
                child: Center(child: DirectionalIcon(data, textDirection: own)),
              ),
            );
            expectMirrored(
              tester,
              find.byType(DirectionalIcon),
              used == TextDirection.rtl,
              what,
            );
          });
        }
      }
    }
  });

  group('the real arrows point the reading way', () {
    for (final String lang in kLangs) {
      final bool rtl = lang == 'ar';

      testWidgets('league back arrow, $lang', (WidgetTester tester) async {
        final C721Parts p = await signedIn(tester);
        await tester.pumpWidget(app(LeagueScreen(account: p.service), lang));
        await settle(tester);
        expectMirrored(
          tester,
          find.descendant(
            of: find.byKey(const Key('league-back')),
            matching: find.byIcon(Icons.arrow_back_rounded),
          ),
          rtl,
          '$lang league back',
        );
      });

      testWidgets('profile back arrow, $lang', (WidgetTester tester) async {
        final C721Parts p = await signedIn(tester);
        await tester.pumpWidget(app(ProfileScreen(account: p.service), lang));
        await settle(tester);
        expectMirrored(
          tester,
          find.descendant(
            of: find.byKey(const Key('profile-back')),
            matching: find.byIcon(Icons.arrow_back_rounded),
          ),
          rtl,
          '$lang profile back',
        );
      });

      for (final (String move, IconData data, int last)
          in <(String, IconData, int)>[
            ('up', Icons.trending_up_rounded, 1),
            ('down', Icons.trending_down_rounded, 3),
            ('same', Icons.trending_flat_rounded, 2),
          ]) {
        testWidgets('league trend arrow $move, $lang', (
          WidgetTester tester,
        ) async {
          final C721Parts p = await signedIn(tester, lastLeague: last);
          await tester.pumpWidget(app(LeagueScreen(account: p.service), lang));
          await settle(tester);
          expectMirrored(
            tester,
            find.descendant(
              of: find.byKey(Key('league-move-$move')),
              matching: find.byIcon(data),
            ),
            rtl,
            '$lang trend $move',
          );
        });
      }

      testWidgets('queue sheet back arrow, $lang', (WidgetTester tester) async {
        final C701Rig r = C701Rig(
          tester,
          C701Variant(Locale(lang), const Size(360, 800)),
          file: 'c803_directional_icon_test.dart',
          row: 'queue sheet back arrow, $lang',
        );
        await runRow(r, () async {
          await r.mount();
          await r.typeName();
          await r.enterQueue();
          await r.pushQueued(1, re: r.idOfLast('find_game'));
          await r.tap(
            find.byKey(queueVsComputerKey),
            what: 'queue-vs-computer',
          );
          await pumpUntilAtRest(
            tester,
            find.byKey(vsComputerTwoKey),
            what: 'vs-computer-2. ${r.repro}',
          );
          expectMirrored(
            tester,
            find.descendant(
              of: find.byKey(const Key('vs-computer-back')),
              matching: find.byIcon(Icons.arrow_back_rounded),
            ),
            rtl,
            '$lang queue sheet back',
          );
        });
      });
    }
  });
}
